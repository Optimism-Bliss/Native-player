import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../util/log.dart';

/// CA bundle for libmpv's TLS on Android (mbedtls has no access to the system store).
///
/// mpv >= 0.40 and FFmpeg >= 8 verify HTTPS certificates by default; without a CA file every https link
/// fails to open. Same approach as mpv-android: ship Mozilla's bundle (assets/tls/cacert.pem, from
/// mpv-android) and point `tls-ca-file` at a copy on disk.
class TlsCa {
  TlsCa._();

  /// Path of the bundle on disk, refreshed when the bundled copy changes; null when it cannot be written.
  static Future<String?> prepare() async {
    try {
      final data = await rootBundle.load('assets/tls/cacert.pem');
      final bytes = data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
      final out = File('${(await getApplicationSupportDirectory()).path}${Platform.pathSeparator}cacert.pem');
      if (!await out.exists() || await out.length() != bytes.length) await out.writeAsBytes(bytes, flush: true);
      return out.path;
    } catch (e) {
      appLog('tls: không chép được cacert.pem ($e)');
      return null;
    }
  }
}
