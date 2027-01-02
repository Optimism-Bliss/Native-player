import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:torbox_strm_player/util/log.dart';

void main() {
  late Directory dir;
  File log() => File('${dir.path}/torbox-strm.log');

  setUp(() {
    dir = Directory.systemTemp.createTempSync('log');
    androidLogDir = dir.path;
  });
  tearDown(() {
    androidLogDir = null;
    dir.deleteSync(recursive: true);
  });

  test('a line is with the system when appLog returns', () {
    for (var i = 0; i < 20; i++) {
      appLog('dòng $i');
      // read through another handle: what a crash right now would leave
      expect(log().readAsLinesSync().last, endsWith(' dòng $i'));
    }
    expect(log().readAsLinesSync(), hasLength(20));
    expect(readLogTail(2).split('\n').map((l) => l.split(' ').last), ['18', '19']);
  });

  test('goes on behind what is there, also what another copy wrote', () {
    log().writeAsStringSync('cũ\n');
    appLog('một');
    log().writeAsStringSync('của bản khác\n', mode: FileMode.append);
    appLog('hai');
    final lines = log().readAsLinesSync();
    expect(lines[0], 'cũ');
    expect(lines[1], endsWith(' một'));
    expect(lines[2], 'của bản khác');
    expect(lines[3], endsWith(' hai'));
  });

  test('begins again when it is over 512 KB', () {
    log().writeAsStringSync('${'x' * 1023}\n' * 513);
    appLog('mới');
    expect(log().readAsLinesSync(), [endsWith(' mới')]);
    appLog('tiếp');
    expect(log().readAsLinesSync(), [endsWith(' mới'), endsWith(' tiếp')]);
  });

  test('comes back after it was deleted, and follows its folder', () async {
    appLog('trước');
    log().deleteSync();
    await Future<void>.delayed(const Duration(milliseconds: 2100));
    appLog('sau');
    expect(log().readAsLinesSync(), [endsWith(' sau')]);

    final other = Directory('${dir.path}/khac');
    androidLogDir = other.path;
    appLog('chỗ khác');
    expect(File('${other.path}/torbox-strm.log').readAsLinesSync(), [endsWith(' chỗ khác')]);
  });
}
