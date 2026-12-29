// Phim tải về máy để xem không cần mạng.
//
// Trang web (chỉ tài khoản được admin cho phép "Tải về") gửi lệnh `download` với link /s của file trên máy chủ.
// - Android: giao cho DownloadManager của hệ thống (SystemDownloads.kt) — tải chạy nền kể cả khi app đã tắt, tự tải
//   tiếp khi có mạng lại, tiến độ trên thanh thông báo; app chỉ hỏi trạng thái để hiện danh sách.
// - Windows / máy khác: app tự tải từng file một (HTTP Range — tải tiếp được khi bị ngắt), chạy khi app còn mở
//   (thu nhỏ cửa sổ vẫn tải).
// - iPhone / iPad: cũng vậy, nhưng iOS cho app ngủ khi rời màn hình → quay lại app thì tự tải tiếp.
// Danh sách + vị trí xem dở lưu ở `index.json`. Phát bằng trình phát của app, kể cả khi không có mạng.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show AppLifecycleListener;
import 'package:path_provider/path_provider.dart';

import '../util/log.dart';

enum DownloadState { queued, downloading, paused, done, error }

class DownloadItem {
  DownloadItem({
    required this.id,
    required this.title,
    required this.fileName,
    required this.url,
    required this.path,
    this.nativeId = 0,
    this.size = 0,
    this.poster = '',
    this.subUrl = '',
    this.subLabel = '',
    this.subLang = '',
    this.subPath = '',
    this.received = 0,
    this.state = DownloadState.queued,
    this.error = '',
    this.positionMs = 0,
    this.durationMs = 0,
    int? added,
  }) : added = added ?? DateTime.now().millisecondsSinceEpoch;

  /// khoá file trên máy chủ
  final String id;
  final String title;
  final String fileName;
  final String url;
  String path;

  /// id trong DownloadManager (Android), 0 = app tự tải
  int nativeId;
  int size;
  final String poster;
  final String subUrl;
  final String subLabel;
  final String subLang;
  String subPath;
  int received;
  DownloadState state;
  String error;
  int positionMs;
  int durationMs;
  final int added;

  double get progress => size > 0 ? (received / size).clamp(0, 1).toDouble() : 0;

  Map<String, Object?> toJson() => {
    'id': id,
    'title': title,
    'fileName': fileName,
    'url': url,
    'path': path,
    'nativeId': nativeId,
    'size': size,
    'poster': poster,
    'subUrl': subUrl,
    'subLabel': subLabel,
    'subLang': subLang,
    'subPath': subPath,
    'received': received,
    'state': state.name,
    'error': error,
    'positionMs': positionMs,
    'durationMs': durationMs,
    'added': added,
  };

  static DownloadItem? fromJson(Object? j) {
    if (j is! Map) return null;
    String s(String k) => j[k] is String ? j[k] as String : '';
    int n(String k) => j[k] is num ? (j[k] as num).toInt() : 0;
    if (s('id').isEmpty || s('path').isEmpty) return null;
    return DownloadItem(
      id: s('id'),
      title: s('title'),
      fileName: s('fileName'),
      url: s('url'),
      path: s('path'),
      nativeId: n('nativeId'),
      size: n('size'),
      poster: s('poster'),
      subUrl: s('subUrl'),
      subLabel: s('subLabel'),
      subLang: s('subLang'),
      subPath: s('subPath'),
      received: n('received'),
      state: DownloadState.values.firstWhere((e) => e.name == s('state'), orElse: () => DownloadState.paused),
      error: s('error'),
      positionMs: n('positionMs'),
      durationMs: n('durationMs'),
      added: n('added'),
    );
  }
}

/// Danh sách tải (một bản cho cả app).
class Downloads extends ChangeNotifier {
  Downloads._();
  static final Downloads instance = Downloads._();

  @visibleForTesting
  Downloads.inDirectory(Directory this._dir);

  /// Android: DownloadManager của hệ thống tải (chạy nền, không tạm dừng được — chỉ huỷ)
  static bool get native => Platform.isAndroid;
  static const _ch = MethodChannel('torboxstrm/downloads');
  Timer? _poll;

  final List<DownloadItem> items = [];
  Directory? _dir;
  Future<void>? _loading;
  DownloadItem? _active;
  HttpClient? _client;
  bool _stop = false;
  Timer? _saveTimer;

  Future<Directory> _folder() async {
    if (_dir != null) return _dir!;
    final base = await getApplicationDocumentsDirectory();
    final d = Directory('${base.path}${Platform.pathSeparator}TorBoxSTRM-downloads');
    if (!await d.exists()) await d.create(recursive: true);
    return _dir = d;
  }

  File _index(Directory d) => File('${d.path}${Platform.pathSeparator}index.json');

  /// Đọc danh sách một lần; ai gọi trong lúc đang đọc cũng chờ đọc xong (thêm phim lúc đó từng ghi đè mất danh sách).
  Future<void> load() => _loading ??= _load();

  Future<void> _load() async {
    try {
      final d = await _folder();
      final f = _index(d);
      if (await f.exists()) {
        final raw = jsonDecode(await f.readAsString());
        if (raw is List) {
          for (final j in raw) {
            final it = DownloadItem.fromJson(j);
            if (it == null) continue;
            // app tự tải mà bị tắt giữa chừng: chờ người dùng bấm tải tiếp (DownloadManager thì vẫn đang tải nền)
            if (it.nativeId == 0 && (it.state == DownloadState.downloading || it.state == DownloadState.queued)) {
              it.state = DownloadState.paused;
            }
            if (Platform.isIOS) {
              it.path = inFolder(it.path, d.path);
              it.subPath = inFolder(it.subPath, d.path);
            }
            items.add(it);
          }
        }
      }
    } catch (e) {
      appLog('downloads: load: $e');
    }
    if (Platform.isIOS) _watchScreen();
    notifyListeners();
    _watch();
  }

  /// iOS đổi thư mục của app sau mỗi lần cập nhật / cài đè (file bên trong được chuyển theo): đường dẫn đã lưu trỏ vào
  /// thư mục cũ, chỉ tên file còn đúng.
  @visibleForTesting
  static String inFolder(String path, String folder) => path.isEmpty ? path : '$folder/${path.split('/').last}';

  // ---------------------------------------------------------------- iOS: chỉ tải khi app ở trên màn hình

  /// Rời app là iOS cho app ngủ, kết nối đang tải bị cắt. File đang tải không tính là lỗi: quay lại app thì tải tiếp.
  bool _wentAway = false;
  Completer<void>? _screen;

  void _watchScreen() {
    AppLifecycleListener(
      onPause: () {
        _wentAway = true;
        _screen ??= Completer<void>();
      },
      onResume: () {
        _screen?.complete();
        _screen = null;
      },
    );
  }

  // ---------------------------------------------------------------- Android: DownloadManager

  Future<void> _enqueueNative(DownloadItem it) async {
    try {
      final r = await _ch.invokeMapMethod<String, Object?>('enqueue', {'url': it.url, 'title': it.title, 'fileName': _fileName(it)});
      it.nativeId = (r?['id'] as num?)?.toInt() ?? 0;
      final p = r?['path'];
      if (p is String && p.isNotEmpty) it.path = p;
      it.state = it.nativeId > 0 ? DownloadState.downloading : DownloadState.error;
      it.error = it.nativeId > 0 ? '' : 'Android không nhận lệnh tải';
    } catch (e) {
      it.state = DownloadState.error;
      it.error = 'Android không nhận lệnh tải: $e';
    }
    notifyListeners();
    await _save();
    _watch();
  }

  String _fileName(DownloadItem it) {
    final dot = it.path.lastIndexOf('.');
    final ext = dot > 0 ? it.path.substring(dot + 1) : 'mkv';
    return '${safeName(it.title.isNotEmpty ? it.title : it.fileName)}.$ext';
  }

  /// Hỏi DownloadManager tiến độ (1,5 giây một lần khi còn file đang tải).
  void _watch() {
    if (!native || _poll != null) return;
    if (!items.any((it) => it.nativeId > 0 && it.state == DownloadState.downloading)) return;
    _poll = Timer.periodic(const Duration(milliseconds: 1500), (_) => unawaited(_pollNative()));
  }

  Future<void> _pollNative() async {
    final active = items.where((it) => it.nativeId > 0 && it.state == DownloadState.downloading).toList();
    if (active.isEmpty) {
      _poll?.cancel();
      _poll = null;
      return;
    }
    List<Object?> rows;
    try {
      rows = await _ch.invokeListMethod<Object?>('query', {'ids': active.map((e) => e.nativeId).toList()}) ?? const [];
    } catch (e) {
      appLog('downloads: query: $e');
      return;
    }
    var changed = false;
    for (final it in active) {
      Map? row;
      for (final r in rows) {
        if (r is Map && (r['id'] as num?)?.toInt() == it.nativeId) row = r;
      }
      if (row == null) {
        // người dùng huỷ trong thanh thông báo / hệ thống xoá
        it.state = DownloadState.error;
        it.error = 'Đã bị huỷ — bấm tải lại';
        changed = true;
        continue;
      }
      final done = (row['done'] as num?)?.toInt() ?? 0;
      final total = (row['total'] as num?)?.toInt() ?? 0;
      if (total > 0) it.size = total;
      it.received = done;
      switch (row['status']) {
        case 'done':
          it.state = DownloadState.done;
          it.received = it.size = total > 0 ? total : await File(it.path).length().catchError((_) => done);
          it.error = '';
          unawaited(_subAfterNative(it));
        case 'failed':
          it.state = DownloadState.error;
          it.error = 'Tải lỗi (mã ${row['reason']}) — bấm tải lại';
        case 'paused':
          // chờ mạng / chờ Wi-Fi: DownloadManager tự tải tiếp
          it.error = 'Đang chờ mạng…';
        default:
          it.error = '';
      }
      changed = true;
    }
    if (changed) {
      notifyListeners();
      _saveSoon();
    }
  }

  Future<void> _subAfterNative(DownloadItem it) async {
    final c = HttpClient()..connectionTimeout = const Duration(seconds: 20);
    try {
      await _fetchSub(c, it);
      await _save();
    } finally {
      c.close(force: true);
    }
  }

  Future<void>? _saving;
  bool _changed = false;

  /// Mỗi lúc chỉ ghi một lần (các lần ghi dùng chung file tạm); thay đổi trong lúc đang ghi vào lần ghi kế tiếp.
  Future<void> _save() {
    _changed = true;
    return _saving ??= () async {
      while (_changed) {
        _changed = false;
        await _write();
      }
      _saving = null;
    }();
  }

  Future<void> _write() async {
    try {
      final d = await _folder();
      final f = _index(d);
      final tmp = File('${f.path}.tmp');
      await tmp.writeAsString(jsonEncode(items.map((e) => e.toJson()).toList()), flush: true);
      await tmp.rename(f.path);
    } catch (e) {
      appLog('downloads: save: $e');
    }
  }

  void _saveSoon() {
    _saveTimer ??= Timer(const Duration(seconds: 2), () {
      _saveTimer = null;
      unawaited(_save());
    });
  }

  /// Trước khi thoát app: ghi nốt thay đổi còn chờ (vị trí đang xem của phim đã tải).
  Future<void> settle() async {
    if (_saveTimer != null) {
      _saveTimer!.cancel();
      _saveTimer = null;
      unawaited(_save());
    }
    await _saving;
  }

  /// Tên dài nhất giữ lại, tính theo byte UTF-8 (chữ Hán, Nhật 3 byte / chữ): Android, Linux, iOS chỉ cho cả tên 255
  /// byte, mà sau tên còn " (2)", đuôi file, ".part" hoặc ".vi.srt".
  static const _nameBytes = 180;

  @visibleForTesting
  static String safeName(String s) {
    var t = s.replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
    if (utf8.encode(t).length > _nameBytes) {
      final out = StringBuffer();
      var n = 0;
      for (final r in t.runes) {
        final c = String.fromCharCode(r);
        n += utf8.encode(c).length;
        if (n > _nameBytes) break;
        out.write(c);
      }
      t = out.toString().trim();
    }
    if (t.isEmpty) return 'video';
    // Windows giữ các tên này cho thiết bị, có đuôi file cũng không tạo được
    return RegExp(r'^(con|prn|aux|nul|com\d|lpt\d)$', caseSensitive: false).hasMatch(t) ? '${t}_' : t;
  }

  /// Đuôi file: của trang gửi, không thì của tên file; chỉ nhận chữ và số.
  @visibleForTesting
  static String safeExt(String ext, String fileName) {
    for (final e in [ext, if (fileName.contains('.')) fileName.split('.').last]) {
      if (RegExp(r'^[A-Za-z0-9]{1,8}$').hasMatch(e)) return e;
    }
    return 'mkv';
  }

  DownloadItem? byId(String id) {
    for (final it in items) {
      if (it.id == id) return it;
    }
    return null;
  }

  /// Thêm một file (đã có thì tải tiếp nếu đang dừng / lỗi). Trả thông báo cho trang.
  Future<String> add({
    required String id,
    required Uri url,
    required String title,
    required String fileName,
    int size = 0,
    String ext = '',
    String poster = '',
    Uri? subUrl,
    String subLabel = '',
    String subLang = '',
  }) async {
    await load();
    final have = byId(id);
    if (have != null) {
      if (have.state == DownloadState.done) return 'Phim này đã tải về máy';
      if (have.state == DownloadState.downloading) return 'Phim này đang tải';
      resume(have);
      return 'Đang tải tiếp';
    }
    final d = await _folder();
    final e = safeExt(ext, fileName);
    final base = safeName(title.isNotEmpty ? title : fileName);
    var path = '${d.path}${Platform.pathSeparator}$base.$e';
    for (var i = 2; await File(path).exists() || items.any((x) => x.path == path); i++) {
      path = '${d.path}${Platform.pathSeparator}$base ($i).$e';
    }
    items.insert(
      0,
      DownloadItem(
        id: id,
        title: title,
        fileName: fileName,
        url: url.toString(),
        path: path,
        size: size,
        poster: poster,
        subUrl: subUrl?.toString() ?? '',
        subLabel: subLabel,
        subLang: subLang,
      ),
    );
    notifyListeners();
    await _save();
    if (native) {
      await _enqueueNative(items.first);
      return items.first.state == DownloadState.error ? items.first.error : 'Đang tải nền — xem tiến độ trên thanh thông báo';
    }
    unawaited(_pump());
    return 'Đã thêm vào danh sách tải';
  }

  /// Tải lần lượt từng file một.
  Future<void> _pump() async {
    if (_active != null) return;
    while (true) {
      DownloadItem? next;
      for (final it in items.reversed) {
        if (it.state == DownloadState.queued) {
          next = it;
          break;
        }
      }
      if (next == null) return;
      _active = next;
      await _screen?.future;
      _wentAway = false;
      await _run(next);
      _active = null;
      await _save();
    }
  }

  /// Kết nối im lặng quá lâu thì coi như đã đứt.
  static const _silence = Duration(seconds: 60);

  /// Chờ trước mỗi lần tự tải tiếp; hết các lần này mà không tải thêm được gì thì báo lỗi.
  @visibleForTesting
  static List<Duration> retryAfter = const [Duration(seconds: 3), Duration(seconds: 15), Duration(seconds: 45)];

  /// GET có Range, tự đi theo chuyển hướng (/s → CDN), giữ Range ở mọi bước.
  Future<HttpClientResponse> _open(HttpClient c, Uri url, int from) async {
    var u = url;
    for (var i = 0; i < 8; i++) {
      final req = await c.getUrl(u).timeout(_silence);
      req.followRedirects = false;
      if (from > 0) req.headers.set(HttpHeaders.rangeHeader, 'bytes=$from-');
      final res = await req.close().timeout(_silence);
      if (res.isRedirect || (res.statusCode >= 300 && res.statusCode < 400)) {
        final loc = res.headers.value(HttpHeaders.locationHeader);
        await res.drain<void>().timeout(_silence);
        if (loc == null) throw const HttpException('chuyển hướng không có địa chỉ');
        u = u.resolve(loc);
        continue;
      }
      return res;
    }
    throw const HttpException('chuyển hướng quá nhiều lần');
  }

  /// Tải một file tới khi xong, bị dừng, hoặc hết cách. File vài chục GB đứt kết nối giữa chừng là chuyện thường: tự tải
  /// tiếp, miễn là mỗi lần còn đi thêm được.
  Future<void> _run(DownloadItem it) async {
    it.state = DownloadState.downloading;
    it.error = '';
    _stop = false;
    notifyListeners();
    for (var tries = 0; ; tries++) {
      final from = it.received;
      try {
        await _fetch(it);
        if (!_stop) {
          it.state = DownloadState.done;
          it.error = '';
          appLog('downloads: xong ${it.fileName}');
          break;
        }
      } catch (e) {
        // HttpException kèm cả link CDN (có khoá trong đó): không ghi vào nhật ký
        appLog('downloads: ${it.fileName}: ${e is HttpException ? e.message : e}');
        if (!_stop && !_wentAway) {
          if (it.received > from) tries = 0;
          if (tries >= retryAfter.length || !_passing(e)) {
            it.state = DownloadState.error;
            it.error = switch (e) {
              TimeoutException() => 'mạng đứng quá lâu — bấm tải tiếp',
              SocketException() => 'mất kết nối mạng — bấm tải tiếp',
              HttpException(:final message) => message,
              _ => '$e',
            };
            break;
          }
          it.error = 'mất kết nối, đang thử lại…';
          notifyListeners();
          await _wait(retryAfter[tries]);
        }
      }
      if (_stop || _wentAway) {
        it.state = _stop ? DownloadState.paused : DownloadState.queued;
        it.error = '';
        break;
      }
    }
    notifyListeners();
  }

  /// Lỗi có thể tự hết: mất mạng, đứt giữa chừng, máy chủ bận. Hết hạn link, hết chỗ trống… thì không.
  static bool _passing(Object e) =>
      e is SocketException || e is TimeoutException || e is HandshakeException || (e is HttpException && e is! _Refused);

  /// Chờ, nhưng bấm Tạm dừng / Xoá thì thôi ngay.
  Future<void> _wait(Duration d) async {
    final until = DateTime.now().add(d);
    while (!_stop && !_wentAway && DateTime.now().isBefore(until)) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
  }

  Future<void> _fetch(DownloadItem it) async {
    final c = _client = HttpClient()..connectionTimeout = const Duration(seconds: 20);
    final part = File('${it.path}.part');
    try {
      var have = await part.exists() ? await part.length() : 0;
      final res = await _open(c, Uri.parse(it.url), have);
      if (res.statusCode == 416 && it.size > 0 && have >= it.size) {
        await res.drain<void>();
      } else {
        if (res.statusCode == 200 && have > 0) have = 0; // máy chủ không tải tiếp được: tải lại từ đầu
        if (res.statusCode != 200 && res.statusCode != 206) {
          await res.drain<void>().timeout(_silence);
          final busy = res.statusCode >= 500 || res.statusCode == HttpStatus.tooManyRequests;
          final message = 'máy chủ trả HTTP ${res.statusCode}';
          throw busy ? HttpException(message) : _Refused(message);
        }
        if (res.contentLength > 0) it.size = have + res.contentLength;
        it.received = have;
        final out = await part.open(mode: have > 0 ? FileMode.append : FileMode.write);
        var last = DateTime.now();
        try {
          await for (final chunk in res.timeout(_silence)) {
            if (_stop) break;
            await out.writeFrom(chunk); // chờ ổ đĩa ghi kịp: mạng nhanh hơn ổ đĩa cũng không dồn vào RAM
            it.received += chunk.length;
            final now = DateTime.now();
            if (now.difference(last).inMilliseconds > 500) {
              last = now;
              it.error = '';
              notifyListeners();
              _saveSoon();
            }
          }
        } finally {
          await out.close();
        }
        if (_stop) return;
        if (it.size > 0 && it.received < it.size) throw const HttpException('mất kết nối giữa chừng — bấm tải tiếp');
      }
      await part.rename(it.path);
      if (it.size <= 0) it.size = await File(it.path).length();
      it.received = it.size;
      await _fetchSub(c, it);
    } finally {
      c.close(force: true);
      _client = null;
    }
  }

  Future<void> _fetchSub(HttpClient c, DownloadItem it) async {
    if (it.subUrl.isEmpty) return;
    try {
      final res = await _open(c, Uri.parse(it.subUrl), 0);
      if (res.statusCode != 200) {
        await res.drain<void>();
        return;
      }
      final ext = it.subUrl.toLowerCase().contains('.vtt') ? 'vtt' : 'srt';
      final dot = it.path.lastIndexOf('.');
      final p = '${dot > 0 ? it.path.substring(0, dot) : it.path}.${it.subLang.isEmpty ? 'sub' : it.subLang}.$ext';
      await res.pipe(File(p).openWrite());
      it.subPath = p;
    } catch (e) {
      appLog('downloads: phụ đề ${it.fileName}: $e');
    }
  }

  void pause(DownloadItem it) {
    if (identical(_active, it)) {
      _stop = true;
      _client?.close(force: true);
    } else if (it.state == DownloadState.queued) {
      it.state = DownloadState.paused;
      notifyListeners();
      unawaited(_save());
    }
  }

  /// File đã tải không còn trên máy (bị xoá bằng app khác): cho tải lại.
  void missing(DownloadItem it) {
    it.state = DownloadState.error;
    it.error = 'không thấy file trên máy — bấm tải lại';
    it.received = 0;
    notifyListeners();
    unawaited(_save());
  }

  void resume(DownloadItem it) {
    if (it.state == DownloadState.done || it.state == DownloadState.downloading) return;
    if (native) {
      // DownloadManager không tải tiếp bản đã huỷ / lỗi: tải lại từ đầu
      final old = it.nativeId;
      if (old > 0) unawaited(_ch.invokeMethod<int>('remove', {'ids': [old]}).catchError((_) => 0));
      it.nativeId = 0;
      it.received = 0;
      unawaited(_enqueueNative(it));
      return;
    }
    it.state = DownloadState.queued;
    it.error = '';
    notifyListeners();
    unawaited(_pump());
  }

  Future<void> remove(DownloadItem it) async {
    if (it.nativeId > 0) {
      // DownloadManager huỷ và xoá file của nó
      try {
        await _ch.invokeMethod<int>('remove', {'ids': [it.nativeId]});
      } catch (e) {
        appLog('downloads: remove: $e');
      }
    }
    if (identical(_active, it)) {
      _stop = true;
      _client?.close(force: true);
      // chờ vòng tải dừng hẳn rồi mới xoá file
      for (var i = 0; i < 50 && identical(_active, it); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    }
    items.remove(it);
    for (final p in [it.path, '${it.path}.part', it.subPath]) {
      if (p.isEmpty) continue;
      try {
        final f = File(p);
        if (await f.exists()) await f.delete();
      } catch (_) {}
    }
    notifyListeners();
    await _save();
  }

  void setPosition(String id, Duration pos, Duration dur) {
    final it = byId(id);
    if (it == null) return;
    it.positionMs = pos.inMilliseconds;
    if (dur.inMilliseconds > 0) it.durationMs = dur.inMilliseconds;
    _saveSoon();
  }

  int get usedBytes => items.fold(0, (a, it) => a + (it.state == DownloadState.done ? it.size : it.received));
}

/// Máy chủ không cho tải (link hết hạn, không có quyền…): thử lại cũng vậy.
class _Refused extends HttpException {
  const _Refused(super.message);
}
