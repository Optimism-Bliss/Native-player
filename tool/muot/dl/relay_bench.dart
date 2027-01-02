// Đo tầng chuyển tiếp DLNA: CDN (https) → máy này → TV (http). Khách đọc là curl ở tiến trình khác.
import 'dart:async';
import 'dart:io';

import 'cast/dlna/relay.dart';

int cpuOf(String tid) => int.parse(File('/proc/self/task/$tid/schedstat').readAsStringSync().split(' ').first);
int procTicks() {
  final f = File('/proc/self/stat').readAsStringSync().split(') ').last.split(' ');
  return int.parse(f[11]) + int.parse(f[12]);
}

Future<void> main(List<String> a) async {
  final relay = await DlnaRelay.start('127.0.0.1');
  relay.allowedPeer = relay.host;
  final url = relay.video(Uri.parse(a[0]));
  final late = <int>[];
  var due = DateTime.now().microsecondsSinceEpoch + 8000;
  final beat = Timer.periodic(const Duration(milliseconds: 8), (_) {
    final now = DateTime.now().microsecondsSinceEpoch;
    late.add(now - due);
    due = now + 8000;
  });
  final tid = File('/proc/thread-self/stat').readAsStringSync().split(' ').first;
  final sw = Stopwatch()..start();
  final cpu = procTicks(), ui = cpuOf(tid);
  final r = await Process.run('curl', ['-s', '-o', '/dev/null', '-w', '%{size_download} %{speed_download} %{http_code}', '$url']);
  final ms = sw.elapsedMilliseconds;
  final cpuMs = (procTicks() - cpu) * 10, uiMs = (cpuOf(tid) - ui) / 1e6;
  beat.cancel();
  late.sort();
  final p = '${r.stdout}'.split(' ');
  final mb = int.parse(p[0]) / 1048576;
  print('chuyển tiếp: ${(mb / ms * 1000).toStringAsFixed(0)} MB/s (http ${p[2]}) | CPU ${(cpuMs * 100 / ms).toStringAsFixed(0)}% (${(cpuMs / mb * 1024 / 1000).toStringAsFixed(2)} s/GB) | luồng chính ${(uiMs * 100 / ms).toStringAsFixed(1)}% '
      '| nhịp 8 ms trễ: p99 ${late[(late.length * .99).floor()] / 1000} lớn nhất ${late.last / 1000} ms');
  exit(0);
}
