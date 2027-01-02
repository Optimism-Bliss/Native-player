// So cách tải cũ (vòng nhận–ghi trên luồng chính) với FileFetch (isolate riêng). dart compile exe rồi chạy.
import 'dart:async';
import 'dart:io';

import 'fetch.dart';

int cpuOf(String tid) => int.parse(File('/proc/self/task/$tid/schedstat').readAsStringSync().split(' ').first);
int cpuAll() => Directory('/proc/self/task').listSync().fold(0, (a, d) {
  try {
    return a + cpuOf(d.path.split('/').last);
  } catch (_) {
    return a;
  }
});
int procTicks() {
  final f = File('/proc/self/stat').readAsStringSync().split(') ').last.split(' ');
  return int.parse(f[11]) + int.parse(f[12]); // 10 ms
}

/// Y như Downloads._fetch trước đây.
Future<void> old(Uri url, String path, void Function(int) progress) async {
  final c = HttpClient()..connectionTimeout = const Duration(seconds: 20);
  final part = File(path);
  final res = await openFollowing(c, url, 0);
  final out = await part.open(mode: FileMode.write);
  var received = 0;
  var last = DateTime.now();
  try {
    await for (final chunk in res.timeout(const Duration(seconds: 60))) {
      await out.writeFrom(chunk);
      received += chunk.length;
      final now = DateTime.now();
      if (now.difference(last).inMilliseconds > 500) {
        last = now;
        progress(received);
      }
    }
  } finally {
    await out.close();
  }
  c.close(force: true);
}

Future<void> main(List<String> a) async {
  final url = Uri.parse(a[1]), path = a[2];
  // luồng giao diện giả: cứ 8 ms phải chạy được một lần
  final late = <int>[];
  var due = DateTime.now().microsecondsSinceEpoch + 8000;
  final beat = Timer.periodic(const Duration(milliseconds: 8), (_) {
    final now = DateTime.now().microsecondsSinceEpoch;
    late.add(now - due);
    due = now + 8000;
  });
  final sw = Stopwatch()..start();
  final cpu = procTicks();
  // thời gian luồng chính bận: đo bằng cách cộng mọi lượt sự kiện không được, nên lấy schedstat của luồng chạy isolate chính
  final uiTid = File('/proc/thread-self/stat').readAsStringSync().split(' ').first;
  final ui = cpuOf(uiTid);
  if (a[0] == 'cu') {
    await old(url, path, (_) {});
  } else {
    await FileFetch(url, path, onProgress: (_, _) {}).done;
  }
  final ms = sw.elapsedMilliseconds;
  final cpuMs = (procTicks() - cpu) * 10, uiMs = (cpuOf(uiTid) - ui) / 1e6;
  beat.cancel();
  late.sort();
  final size = File(path).lengthSync();
  double q(double p) => late[((late.length - 1) * p).round()] / 1000;
  print('${a[0]} ${url.scheme}: ${(size / 1048576 / ms * 1000).toStringAsFixed(0)} MB/s, $ms ms | CPU cả tiến trình ${(cpuMs * 100 / ms).toStringAsFixed(0)}% '
      '(${(cpuMs / (size / 1073741824) / 1000).toStringAsFixed(2)} s/GB) | luồng chính ${(uiMs * 100 / ms).toStringAsFixed(1)}% | nhịp 8 ms trễ: giữa ${q(.5)} p99 ${q(.99)} lớn nhất ${q(1)} ms');
  exit(0);
}
