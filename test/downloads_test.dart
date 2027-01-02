import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:torbox_strm_player/download/downloads.dart';

void main() {
  test('iOS: thư mục app đổi sau khi cập nhật, phim đã tải vẫn tìm thấy', () {
    const old = '/var/mobile/Containers/Data/Application/AAAA/Documents/TorBoxSTRM-downloads';
    const now = '/var/mobile/Containers/Data/Application/BBBB/Documents/TorBoxSTRM-downloads';
    expect(Downloads.inFolder('$old/Phim hay (2).mkv', now), '$now/Phim hay (2).mkv');
    expect(Downloads.inFolder('$now/Phim hay.mkv', now), '$now/Phim hay.mkv');
    expect(Downloads.inFolder('', now), '');
  });

  test('tên file: đủ ngắn tính theo byte, bỏ ký tự cấm, tránh tên thiết bị của Windows', () {
    final long = '花木兰之巾帼英豪' * 30;
    final name = Downloads.safeName(long);
    expect(utf8.encode(name).length, lessThanOrEqualTo(180));
    expect(long.startsWith(name), isTrue);
    expect(Downloads.safeName('🎬' * 100).runes.every((r) => r == 0x1F3AC), isTrue, reason: 'không cắt đôi một ký tự');
    expect(Downloads.safeName('A/B: "C"?\n<D>'), 'A B C D');
    expect(Downloads.safeName('Con'), 'Con_');
    expect(Downloads.safeName('Con đường'), 'Con đường');
    expect(Downloads.safeName(' /// '), 'video');
  });

  test('đuôi file chỉ nhận chữ và số', () {
    expect(Downloads.safeExt('mp4', 'x.mkv'), 'mp4');
    expect(Downloads.safeExt('', 'x.y.avi'), 'avi');
    expect(Downloads.safeExt('../../x', 'phim'), 'mkv');
    expect(Downloads.safeExt('mkv/..', 'phim.t s'), 'mkv');
  });

  group('tải', () {
    late HttpServer server;
    late Directory dir;
    late Downloads dl;
    final film = List<int>.generate(300000, (i) => (i * 7 + i ~/ 251) & 0xff);
    final asked = <String>[];

    /// Bao nhiêu byte thì cắt kết nối ở mỗi lần hỏi (hết danh sách = gửi đủ); -1 = trả lỗi 503.
    var cuts = <int>[];
    var status = 0;

    /// Gửi từng này byte rồi im lặng, không cắt; 0 = gửi hết.
    var holdAt = 0;

    setUp(() async {
      asked.clear();
      cuts = [];
      status = holdAt = 0;
      Downloads.retryAfter = const [Duration(milliseconds: 20), Duration(milliseconds: 20), Duration(milliseconds: 20)];
      dir = await Directory.systemTemp.createTemp('tbs-dl');
      dl = Downloads.inDirectory(dir);
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((req) async {
        final res = req.response;
        if (req.uri.path == '/s/film') {
          // máy chủ chuyển hướng sang CDN
          await res.redirect(Uri.parse('http://127.0.0.1:${server.port}/cdn/film'));
          return;
        }
        asked.add(req.headers.value('range') ?? '-');
        if (status != 0) {
          res.statusCode = status;
          await res.close();
          return;
        }
        final from = int.tryParse(RegExp(r'bytes=(\d+)-').firstMatch(req.headers.value('range') ?? '')?.group(1) ?? '') ?? 0;
        final cut = cuts.isEmpty ? null : cuts.removeAt(0);
        if (cut == -1) {
          res.statusCode = 503;
          await res.close();
          return;
        }
        final socket = await res.detachSocket(writeHeaders: false);
        final left = film.sublist(from);
        socket.write(
          'HTTP/1.1 ${from > 0 ? '206 Partial Content' : '200 OK'}\r\nContent-Length: ${left.length}\r\nConnection: close\r\n\r\n',
        );
        if (holdAt > 0) {
          socket.add(left.sublist(0, holdAt));
          return;
        }
        socket.add(cut == null ? left : left.sublist(0, cut));
        await socket.flush();
        cut == null ? await socket.close() : socket.destroy();
      });
    });

    tearDown(() async {
      await server.close(force: true);
      await dl.settle();
      await dir.delete(recursive: true);
    });

    Future<DownloadItem> add() async {
      await dl.add(id: 'a' * 32, url: Uri.parse('http://127.0.0.1:${server.port}/s/film'), title: 'Phim', fileName: 'phim.mkv');
      return dl.items.single;
    }

    Future<void> until(bool Function() done) async {
      for (var i = 0; i < 500 && !done(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(done(), isTrue, reason: 'state ${dl.items.map((e) => '${e.state} ${e.error}')}');
    }

    test('đứt giữa chừng nhiều lần: tự tải tiếp từ chỗ đã có, file đủ và đúng', () async {
      cuts = [1000, 50000, -1, 100000, 7];
      final it = await add();
      await until(() => it.state == DownloadState.done);
      expect(await File(it.path).readAsBytes(), film);
      expect(asked.first, '-');
      expect(asked.length, 6);
      expect(it.size, film.length);
    });

    test('không tải thêm được gì sau mấy lần thử: báo lỗi, bấm tải tiếp thì đi từ chỗ cũ', () async {
      cuts = [40000, 0, 0, 0];
      final it = await add();
      await until(() => it.state == DownloadState.error);
      expect(asked.length, 4);
      expect(it.error, isNotEmpty);
      dl.resume(it);
      await until(() => it.state == DownloadState.done);
      expect(asked.last, isNot('-'));
      expect(await File(it.path).readAsBytes(), film);
    });

    test('máy chủ từ chối (link hết hạn): không thử đi thử lại', () async {
      status = 403;
      final it = await add();
      await until(() => it.state == DownloadState.error);
      expect(asked.length, 1);
      expect(it.error, contains('403'));
    });

    test('tạm dừng lúc đang nhận: phần đã nhận nằm đủ trên đĩa, tải tiếp đi từ đúng chỗ đó', () async {
      holdAt = 123456;
      final it = await add();
      await until(() => it.received == holdAt);
      expect(it.state, DownloadState.downloading);
      expect(it.size, film.length);
      dl.pause(it);
      await until(() => it.state == DownloadState.paused);
      expect(await File('${it.path}.part').length(), 123456);
      holdAt = 0;
      dl.resume(it);
      await until(() => it.state == DownloadState.done);
      expect(asked, ['-', 'bytes=123456-']);
      expect(await File(it.path).readAsBytes(), film);
      expect(await File('${it.path}.part').exists(), isFalse);
    });

    test('xoá lúc đang nhận: không còn gì trên đĩa', () async {
      holdAt = 5000;
      final it = await add();
      await until(() => it.received == holdAt);
      await dl.remove(it);
      expect(dl.items, isEmpty);
      expect([for (final f in dir.listSync()) f.path.split('/').last], ['index.json']);
    });

    test('danh sách ghi ra đĩa đúng bản mới nhất dù nhiều nơi cùng ghi', () async {
      final it = await add();
      await until(() => it.state == DownloadState.done);
      for (var i = 0; i < 20; i++) {
        dl.setPosition(it.id, Duration(seconds: i), const Duration(minutes: 90));
        if (i.isEven) dl.missing(it);
      }
      await dl.settle();
      final saved = jsonDecode(await File('${dir.path}/index.json').readAsString()) as List;
      expect((saved.single as Map)['positionMs'], 19000);
      final again = Downloads.inDirectory(dir);
      await Future.wait([again.load(), again.load()]);
      expect(again.items.single.positionMs, 19000);
    });
  });
}
