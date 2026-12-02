import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:torbox_strm_player/tv/protocol.dart';

void main() {
  test('TV ở dải mạng khác: không tới được, trả ngay không chờ', () async {
    // 192.0.2.0/24 (TEST-NET-1) không bao giờ là mạng của máy chạy test
    const tv = PairedTv(host: '192.0.2.10', port: 8790, token: 't', name: 'TV');
    final sw = Stopwatch()..start();
    expect(await tv.reachable(), isFalse);
    expect(sw.elapsedMilliseconds, lessThan(500));
  });

  test('TV cùng dải mạng, đang nghe: tới được', () async {
    final ifaces = await NetworkInterface.list(type: InternetAddressType.IPv4, includeLoopback: false);
    if (ifaces.isEmpty) return;
    final addr = ifaces.first.addresses.first;
    final server = await ServerSocket.bind(addr, 0);
    addTearDown(server.close);
    server.listen((s) => s.destroy());
    final tv = PairedTv(host: addr.address, port: server.port, token: 't', name: 'TV');
    expect(await PairedTv.sameSubnet(addr.address), isTrue);
    expect(await tv.reachable(), isTrue);
  });
}
