// ignore_for_file: avoid_print
// A line in the log: forced onto the disk each time (before) and written through an open file (now). dart run log_bench.dart
import 'dart:convert';
import 'dart:io';

void main() {
  final dir = Directory.systemTemp.createTempSync('logbench');
  final path = '${dir.path}${Platform.pathSeparator}a.log';
  void before(String m) {
    final file = File(path);
    file.parent.createSync(recursive: true);
    if (file.existsSync() && file.lengthSync() > 512 * 1024) file.deleteSync();
    file.writeAsStringSync('${DateTime.now().toIso8601String()} $m\n', mode: FileMode.append, flush: true);
  }

  RandomAccessFile? open;
  void now(String m) {
    final log = open ??= File('$path.2').openSync(mode: FileMode.writeOnlyAppend);
    final end = log.lengthSync();
    log.setPositionSync(end);
    log.writeFromSync(utf8.encode('${DateTime.now().toIso8601String()} $m\n'));
  }

  for (final (name, f) in [('warm up', before), ('before', before), ('now', now), ('before', before), ('now', now)]) {
    final us = <int>[];
    for (var i = 0; i < 300; i++) {
      final t = Stopwatch()..start();
      f('web window: load error connection: The server could not be reached.');
      us.add(t.elapsedMicroseconds);
      if (i % 10 == 0) sleep(const Duration(milliseconds: 5));
    }
    us.sort();
    print('$name: median ${us[150]} us, p95 ${us[285]} us, max ${us.last} us, sum ${us.fold<int>(0, (a, b) => a + b) ~/ 1000} ms / 300 lines');
  }
  open?.closeSync();
  dir.deleteSync(recursive: true);
}
