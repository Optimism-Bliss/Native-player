/// SSDP discovery of DLNA Media Renderers (UPnP M-SEARCH on 239.255.255.250:1900).
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

import '../../util/log.dart';
import 'device.dart';

const _searchTargets = [
  'urn:schemas-upnp-org:device:MediaRenderer:1',
  'urn:schemas-upnp-org:service:AVTransport:1',
];

String mSearch(String st, {int mx = 2}) =>
    'M-SEARCH * HTTP/1.1\r\n'
    'HOST: 239.255.255.250:1900\r\n'
    'MAN: "ssdp:discover"\r\n'
    'MX: $mx\r\n'
    'ST: $st\r\n'
    'USER-AGENT: TorBoxSTRM/1 UPnP/1.1 DLNADOC/1.50\r\n'
    '\r\n';

/// LOCATION header of an SSDP answer / NOTIFY (null when it is not one).
Uri? ssdpLocation(String packet) {
  for (final line in const LineSplitter().convert(packet)) {
    final i = line.indexOf(':');
    if (i <= 0) continue;
    if (line.substring(0, i).trim().toLowerCase() == 'location') {
      final u = Uri.tryParse(line.substring(i + 1).trim());
      if (u != null && (u.isScheme('http') || u.isScheme('https')) && u.host.isNotEmpty) return u;
    }
  }
  return null;
}

/// Android drops multicast packets for apps that do not hold a WifiManager.MulticastLock.
const _net = MethodChannel('torboxstrm/intent');
Future<void> _multicastLock(bool on) async {
  if (!Platform.isAndroid) return;
  try {
    await _net.invokeMethod('multicastLock', {'on': on});
  } on Object catch (e) {
    appLog('dlna: multicast lock: $e');
  }
}

/// Renderers answering within [wait]; each description is fetched once. Sorted by name.
Future<List<DlnaRenderer>> discoverRenderers({Duration wait = const Duration(seconds: 3)}) async {
  await _multicastLock(true);
  final found = <String, DlnaRenderer>{};
  final pending = <Future<void>>[];
  final seen = <Uri>{};
  final http = HttpClient()..connectionTimeout = const Duration(seconds: 3);
  RawDatagramSocket? socket;
  try {
    socket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
    socket.broadcastEnabled = true;
    socket.multicastHops = 4;
    final group = InternetAddress('239.255.255.250');
    void send() {
      for (final st in _searchTargets) {
        socket!.send(utf8.encode(mSearch(st)), group, 1900);
      }
    }

    final sub = socket.listen((ev) {
      if (ev != RawSocketEvent.read) return;
      final d = socket!.receive();
      if (d == null) return;
      final loc = ssdpLocation(latin1.decode(d.data, allowInvalid: true));
      if (loc == null || !seen.add(loc)) return;
      pending.add(() async {
        try {
          final req = await http.getUrl(loc).timeout(const Duration(seconds: 3));
          final res = await req.close().timeout(const Duration(seconds: 3));
          final body = await res.transform(utf8.decoder).join().timeout(const Duration(seconds: 3));
          final r = parseDeviceDescription(body, loc);
          if (r != null) found[r.udn] = r;
        } on Object catch (e) {
          appLog('dlna: mô tả $loc lỗi: $e');
        }
      }());
    });
    send();
    // UDP is lossy: ask again half-way
    await Future<void>.delayed(wait ~/ 2);
    send();
    await Future<void>.delayed(wait ~/ 2);
    await sub.cancel();
    await Future.wait(pending).timeout(const Duration(seconds: 4), onTimeout: () => const []);
  } on Object catch (e) {
    appLog('dlna: tìm TV lỗi: $e');
  } finally {
    socket?.close();
    http.close(force: true);
    await _multicastLock(false);
  }
  final list = found.values.toList()..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
  appLog('dlna: tìm thấy ${list.length} TV: ${list.join('; ')}');
  return list;
}

/// The renderer at a remembered description URL (TVs keep their address on a home network).
Future<DlnaRenderer?> rendererAt(Uri location) async {
  final http = HttpClient()..connectionTimeout = const Duration(seconds: 2);
  try {
    final res = await (await http.getUrl(location)).close().timeout(const Duration(seconds: 3));
    return parseDeviceDescription(await res.transform(utf8.decoder).join(), location);
  } on Object {
    return null;
  } finally {
    http.close(force: true);
  }
}
