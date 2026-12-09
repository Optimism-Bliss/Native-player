// Live test against a software renderer on the LAN (gmediarender): DLNA_IT=<url of a test video> flutter test test/dlna_live_test.dart
// ignore_for_file: avoid_print
@Tags(['live'])
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:torbox_strm_player/cast/dlna/session.dart';
import 'package:torbox_strm_player/cast/dlna/ssdp.dart';

void main() {
  final video = Platform.environment['DLNA_IT'];
  test('discover, play direct, seek, position, pause, stop; then through the relay', () async {
    final list = await discoverRenderers(wait: const Duration(seconds: 4));
    final tv = list.firstWhere((r) => r.name == 'TestTV');
    print('found: $tv av=${tv.avTransport}');

    for (final relay in [false, true]) {
      final s = DlnaSession(tv, DlnaMedia(key: 'k', url: Uri.parse(video!), title: 'Thử & DLNA', start: const Duration(seconds: 30)));
      await s.start(forceRelay: relay, wait: const Duration(seconds: 15));
      print('${relay ? 'relay' : 'direct'}: path=${s.status.value.path}');
      expect(s.status.value.path, relay ? DlnaPath.relay : DlnaPath.direct);
      await Future<void>.delayed(const Duration(seconds: 6));
      final st = s.status.value;
      print('state=${st.state} pos=${st.position} dur=${st.duration}');
      expect(st.state, 'PLAYING');
      expect(st.position, greaterThanOrEqualTo(const Duration(seconds: 25)), reason: 'resume seek to 30 s');
      await s.seekTo(const Duration(seconds: 80));
      await Future<void>.delayed(const Duration(seconds: 3));
      expect(s.status.value.position, greaterThanOrEqualTo(const Duration(seconds: 78)));
      await s.togglePause();
      await Future<void>.delayed(const Duration(seconds: 2));
      expect(s.status.value.state, 'PAUSED_PLAYBACK');
      await s.close();
    }
  }, skip: video == null ? 'set DLNA_IT' : false, timeout: const Timeout(Duration(minutes: 3)));
}
