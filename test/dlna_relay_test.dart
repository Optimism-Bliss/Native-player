import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:torbox_strm_player/cast/dlna/relay.dart';

void main() {
  test('relay: HEAD answered from a 1-byte GET (upstream refuses HEAD), ranges passed through, only the TV served', () async {
    final data = List<int>.generate(5000, (i) => i % 251);
    final up = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    up.listen((r) async {
      if (r.method == 'HEAD') {
        r.response.statusCode = 405;
      } else {
        final m = RegExp(r'bytes=(\d+)-(\d*)').firstMatch(r.headers.value('range') ?? '');
        if (m != null) {
          final a = int.parse(m[1]!), b = m[2]!.isEmpty ? data.length - 1 : int.parse(m[2]!);
          r.response
            ..statusCode = 206
            ..headers.set('content-range', 'bytes $a-$b/${data.length}')
            ..contentLength = b - a + 1
            ..add(data.sublist(a, b + 1));
        } else {
          r.response
            ..contentLength = data.length
            ..add(data);
        }
      }
      await r.response.close();
    });
    final relay = await DlnaRelay.start('127.0.0.1');
    relay.allowedPeer = relay.host; // the test client connects from this machine's address
    final url = relay.video(Uri.parse('http://127.0.0.1:${up.port}/s/abc.mkv'));
    final c = HttpClient();

    final h = await (await c.openUrl('HEAD', url)).close();
    expect(h.statusCode, 200);
    expect(h.headers.value('content-length'), '5000');
    expect(h.headers.value('contentFeatures.dlna.org'), startsWith('DLNA.ORG_OP=01'));
    expect(h.headers.contentType?.mimeType, 'video/x-matroska');
    await h.drain<void>();

    final rq = await c.getUrl(url);
    rq.headers.set('range', 'bytes=100-199');
    final g = await rq.close();
    expect(g.statusCode, 206);
    final body = await g.fold<List<int>>([], (a, b) => a..addAll(b));
    expect(body, data.sublist(100, 200));

    // another device on the network: nothing
    relay.allowedPeer = '10.9.9.9';
    final x = await (await c.getUrl(url)).close();
    expect(x.statusCode, 404);
    await x.drain<void>();

    c.close(force: true);
    await relay.close();
    await up.close(force: true);
  });
}
