import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:torbox_strm_player/update/updater.dart';

void main() {
  test('parses tags and pubspec versions', () {
    expect(parseVersion('v0.4.3'), [0, 4, 3]);
    expect(parseVersion('0.4.3+7'), [0, 4, 3]);
    expect(parseVersion('v1.0.0-beta.2'), [1, 0, 0]);
  });

  test('a test build is offered the release of the same number', () {
    expect(isUpdate('v2.6.0', '2.6.0-dev'), isTrue);
    expect(isUpdate('v2.6.0', '2.6.0'), isFalse);
    expect(isUpdate('v2.5.3', '2.6.0-dev'), isFalse);
    expect(isUpdate('v2.6.1', '2.6.0'), isTrue);
  });

  test('compares versions numerically', () {
    expect(compareVersions(parseVersion('v0.4.10'), parseVersion('0.4.9')), greaterThan(0));
    expect(compareVersions(parseVersion('v0.4.2'), parseVersion('0.4.2+6')), 0);
    expect(compareVersions(parseVersion('v0.3.9'), parseVersion('0.4.0')), lessThan(0));
    expect(compareVersions(parseVersion('v1'), parseVersion('0.9.9')), greaterThan(0));
  });

  group('download', () {
    late HttpServer http;
    late Directory dir;
    final build = List<int>.generate(200000, (i) => i & 0xff);
    late Future<void> Function(HttpResponse res) answer;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('tbs-up');
      http = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      http.listen((req) => answer(req.response).catchError((_) {}));
    });
    tearDown(() async {
      await http.close(force: true);
      await dir.delete(recursive: true);
    });
    ReleaseAsset asset({int? size}) =>
        ReleaseAsset(name: 'app.bin', url: Uri.parse('http://127.0.0.1:${http.port}/app.bin'), size: size ?? build.length);

    test('whole file, with progress', () async {
      answer = (res) async {
        res.contentLength = build.length;
        res.add(build);
        await res.close();
      };
      final seen = <double>[];
      final f = await Updater.download(asset(), seen.add, into: dir);
      expect(await f.readAsBytes(), build);
      expect(seen.last, 1.0);
    });

    test('"Huỷ" ends it at once, also when the server has gone quiet', () async {
      final half = Completer<void>();
      answer = (res) async {
        res.contentLength = build.length;
        res.add(build.sublist(0, 100000));
        await res.flush();
        half.complete();
        await Completer<void>().future;
      };
      final cancel = Completer<void>();
      final done = expectLater(Updater.download(asset(), (_) {}, cancel: cancel.future, into: dir), throwsA(anything));
      await half.future;
      final clock = Stopwatch()..start();
      cancel.complete();
      await done;
      expect(clock.elapsed, lessThan(const Duration(seconds: 2)));
    });

    test('a file cut short is not installed', () async {
      answer = (res) async {
        res.add(build.sublist(0, 100000)); // no length given: looks complete
        await res.close();
      };
      await expectLater(Updater.download(asset(), (_) {}, into: dir), throwsA(isA<FileSystemException>()));
    });
  });
}
