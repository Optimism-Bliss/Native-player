/// Nhận một file về đĩa ở isolate riêng.
///
/// Qua HTTPS mỗi mẩu nhận được chỉ 8 KB: mạng nhanh thì mỗi giây có hàng nghìn lượt nhận rồi ghi. Làm việc đó ở luồng giao
/// diện thì phim đang xem và trang đang cuộn khựng theo; ở đây giao diện chỉ nghe tiến độ nửa giây một lần.
library;

import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' show min;
import 'dart:typed_data';

/// Kết nối im lặng quá lâu thì coi như đã đứt.
const fetchSilence = Duration(seconds: 60);

/// Máy chủ không cho tải (link hết hạn, không có quyền…): thử lại cũng vậy.
class FetchRefused extends HttpException {
  const FetchRefused(super.message);
}

HttpClient fetchClient() => HttpClient()..connectionTimeout = const Duration(seconds: 20);

/// GET có Range, tự đi theo chuyển hướng (/s → CDN), giữ Range ở mọi bước.
Future<HttpClientResponse> openFollowing(HttpClient c, Uri url, int from) async {
  var u = url;
  for (var i = 0; i < 8; i++) {
    final req = await c.getUrl(u).timeout(fetchSilence);
    req.followRedirects = false;
    if (from > 0) req.headers.set(HttpHeaders.rangeHeader, 'bytes=$from-');
    final res = await req.close().timeout(fetchSilence);
    if (res.isRedirect || (res.statusCode >= 300 && res.statusCode < 400)) {
      final loc = res.headers.value(HttpHeaders.locationHeader);
      await res.drain<void>().timeout(fetchSilence);
      if (loc == null) throw const HttpException('chuyển hướng không có địa chỉ');
      u = u.resolve(loc);
      continue;
    }
    return res;
  }
  throw const HttpException('chuyển hướng quá nhiều lần');
}

/// Một lượt tải, tiếp vào chỗ [part] đang có (chưa có thì từ đầu).
class FileFetch {
  /// [size]: cỡ file đã biết, 0 = chưa. [onProgress]: đã có bao nhiêu byte, trên tổng bao nhiêu (0 = máy chủ không nói).
  FileFetch(Uri url, String part, {int size = 0, required this.onProgress}) {
    _port.listen(_onMessage);
    Isolate.spawn(_work, (_port.sendPort, url.toString(), part, size), onExit: _port.sendPort, onError: _port.sendPort).then<void>((_) {}, onError: _end);
  }

  final void Function(int received, int size) onProgress;
  final _port = ReceivePort();
  final _done = Completer<void>();
  SendPort? _orders;
  bool _stopped = false;

  /// Xong khi cả file đã nằm trên đĩa, hoặc đã dừng theo [stop]. Hỏng thì ném đúng lỗi mạng / lỗi đĩa đã gặp; phần đã nhận
  /// được giữ lại. Lúc này file đã đóng, đổi tên hay xoá được.
  Future<void> get done => _done.future;

  void stop() {
    _stopped = true;
    _orders?.send(null);
  }

  void _onMessage(Object? m) {
    switch (m) {
      case final SendPort orders:
        _orders = orders;
        if (_stopped) orders.send(null);
      case (final int received, final int size):
        onProgress(received, size);
      case _Done():
        _end();
      case _Failed(:final error):
        _end(error);
      default: // isolate kết thúc mà chưa báo gì
        _end(HttpException(m is List && m.isNotEmpty ? '${m.first}' : 'luồng tải dừng giữa chừng'));
    }
  }

  void _end([Object? error]) {
    if (_done.isCompleted) return;
    _port.close();
    error == null || _stopped ? _done.complete() : _done.completeError(error);
  }
}

class _Done {
  const _Done();
}

class _Failed {
  const _Failed(this.error);
  final Object error;
}

/// Gom từng này rồi mới ghi: mỗi lần ghi là một lượt sang luồng đĩa và về.
const _block = 1 << 20;

Future<void> _work((SendPort, String, String, int) job) async {
  final (out, url, part, size) = job;
  final client = fetchClient();
  final orders = ReceivePort();
  var stopped = false;
  orders.listen((_) {
    stopped = true;
    client.close(force: true);
  });
  out.send(orders.sendPort);
  try {
    await _receive(client, Uri.parse(url), File(part), size, out.send, () => stopped);
    out.send(const _Done());
  } catch (e) {
    out.send(_Failed(_plain(e)));
  } finally {
    client.close(force: true);
    orders.close();
  }
}

Future<void> _receive(HttpClient client, Uri url, File part, int size, void Function((int, int)) tell, bool Function() stopped) async {
  var have = await part.exists() ? await part.length() : 0;
  final res = await openFollowing(client, url, have);
  if (res.statusCode == HttpStatus.requestedRangeNotSatisfiable && size > 0 && have >= size) {
    await res.drain<void>();
    return tell((have, size));
  }
  if (res.statusCode == HttpStatus.ok && have > 0) have = 0; // máy chủ không tải tiếp được: tải lại từ đầu
  if (res.statusCode != HttpStatus.ok && res.statusCode != HttpStatus.partialContent) {
    await res.drain<void>().timeout(fetchSilence);
    final busy = res.statusCode >= 500 || res.statusCode == HttpStatus.tooManyRequests;
    final message = 'máy chủ trả HTTP ${res.statusCode}';
    throw busy ? HttpException(message) : FetchRefused(message);
  }
  if (res.contentLength > 0) size = have + res.contentLength;
  tell((have, size));

  final file = await part.open(mode: have > 0 ? FileMode.append : FileMode.write);
  // hai khối dùng luân phiên: ghi khối này trong lúc nhận vào khối kia; đĩa chậm hơn mạng thì chờ, không dồn vào RAM
  var filling = Uint8List(_block), full = Uint8List(_block), filled = 0;
  Future<void> writing = Future.value();
  Future<void> write() async {
    await writing;
    if (filled == 0) return;
    (filling, full) = (full, filling);
    writing = file.writeFrom(full, 0, filled)..ignore();
    filled = 0;
  }

  var told = have, due = false;
  final beat = Timer.periodic(const Duration(milliseconds: 500), (_) {
    due = true; // mạng chậm: không để phần đã nhận nằm lâu trong RAM
    if (told == have) return;
    told = have;
    tell((have, size));
  });
  try {
    await for (final chunk in res.timeout(fetchSilence)) {
      if (stopped()) break;
      for (var at = 0; at < chunk.length;) {
        final n = min(chunk.length - at, _block - filled);
        filling.setRange(filled, filled + n, chunk, at);
        at += n;
        filled += n;
        if (filled == _block) await write();
      }
      have += chunk.length;
      if (!due) continue;
      due = false;
      await write();
    }
  } finally {
    beat.cancel();
    try {
      await write();
      await writing;
    } finally {
      await file.close();
      tell((have, size));
    }
  }
  if (!stopped() && size > 0 && have < size) throw const HttpException('mất kết nối giữa chừng — bấm tải tiếp');
}

/// Lỗi gửi được sang isolate khác, cùng loại với lỗi gốc.
Object _plain(Object e) => switch (e) {
  FetchRefused() => e,
  HttpException(:final message) => HttpException(message),
  TimeoutException(:final message) => TimeoutException(message),
  // không kèm địa chỉ máy chủ: lỗi này đi vào nhật ký
  SocketException(:final message, :final osError) => SocketException(
    [message.replaceAll(RegExp("'[^']*'"), '…'), ?osError?.message].join(', '),
  ),
  HandshakeException(:final message) => HandshakeException(message),
  FileSystemException(:final message, :final osError) => FileSystemException(osError == null ? message : '$message: ${osError.message}'),
  _ => HttpException('$e'),
};
