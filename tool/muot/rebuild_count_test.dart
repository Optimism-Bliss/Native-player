// Đếm số lần dựng lại / khung hình của màn phát khi vị trí phát chạy (bản đo, không thuộc app).
// ignore_for_file: invalid_use_of_protected_member
import 'dart:async';
import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' as w;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:torbox_strm_player/bridge.dart';
import 'package:torbox_strm_player/player/hdr/hdr_service.dart';
import 'package:torbox_strm_player/player/playback_controller.dart';
import 'package:torbox_strm_player/player/player_host.dart';
import 'package:torbox_strm_player/player/player_screen.dart';
import 'package:torbox_strm_player/theme.dart';

final built = <String, int>{};

void main() {
  late PlayerHost host;
  final remote = PlayerRemote();

  Future<void> start(WidgetTester t) async {
    SharedPreferences.setMockInitialValues({});
    HdrService.resetForTest();
    PlaybackController.resetForTest();
    final m = t.binding.defaultBinaryMessenger;
    for (final c in ['torboxstrm/media3', 'torboxstrm/hdr', 'window_manager', 'torboxstrm/pip']) {
      m.setMockMethodCallHandler(MethodChannel(c), (call) async => call.method == 'create' ? true : null);
    }
    t.view.physicalSize = const Size(2560, 1440);
    t.view.devicePixelRatio = 1.5;
    addTearDown(t.view.reset);
    PlayerHost.shared = host = await PlayerHost.createMedia3();
    await t.pumpWidget(MaterialApp(
      theme: buildTheme(),
      home: PlayerScreen(
        request: PlayRequest(queue: [QueueItem(key: 'film-aaaa', url: Uri.parse('https://s.example/s/a.mkv'), title: 'Phim')], index: 0, start: Duration.zero),
        remote: remote,
        onProgress: (_, _, _) {},
        onClosed: (_) {},
      ),
    ));
    for (var i = 0; i < 10; i++) {
      await t.pump(const Duration(milliseconds: 20));
    }
    expect(remote.controller, isNotNull);
  }

  Map<String, Object?> state(int ms) => {
    'position': ms, 'duration': 7200000, 'buffered': ms + 60000, 'playing': true, 'buffering': false, 'ended': false,
    'width': 1920, 'height': 1080,
    'audio': [{'id': '1:0', 'language': 'vi', 'codec': 'aac', 'channels': 2, 'selected': true}],
    'subs': [{'id': '2:0', 'language': 'vi', 'codec': 'subrip', 'selected': true}],
    'video': [{'id': '0:0', 'codec': 'hevc', 'width': 1920, 'height': 1080, 'selected': true}],
  };

  Future<void> native(WidgetTester t, Map<String, Object?> s) => t.binding.defaultBinaryMessenger.handlePlatformMessage(
    'torboxstrm/media3', const StandardMethodCodec().encodeMethodCall(MethodCall('state', s)), (_) {});

  void mpv(int ms) {
    final p = host.player.platform!;
    p.state = p.state.copyWith(position: Duration(milliseconds: ms), buffer: Duration(milliseconds: ms + 60000));
    p.positionController.add(Duration(milliseconds: ms));
    p.bufferController.add(Duration(milliseconds: ms + 60000));
  }

  /// [ticks] nhịp, mỗi nhịp [step]; trả (khung hình, số lần dựng lại, layout, paint).
  Future<void> count(WidgetTester t, String name, int ticks, Duration step, FutureOr<void> Function(int ms) tick, {int from = 10000, bool keep = false}) async {
    built.clear();
    var frames = 0;
    w.debugOnRebuildDirtyWidget = (e, once) => built[e.widget.runtimeType.toString()] = (built[e.widget.runtimeType.toString()] ?? 0) + 1;
    var paints = 0;
    debugOnProfilePaint = (o) => paints++;
    for (var i = 1; i <= ticks; i++) {
      if (keep && i % 10 == 0) remote.controller!.notice; // giữ chỗ
      await tick(from + i * step.inMilliseconds);
      await t.idle();
      if (t.binding.hasScheduledFrame) frames++;
      await t.pump(step);
    }
    w.debugOnRebuildDirtyWidget = null;
    debugOnProfilePaint = null;
    final total = built.values.fold(0, (a, b) => a + b);
    final top = (built.entries.toList()..sort((a, b) => b.value - a.value)).take(14).map((e) => '${e.key} ${e.value}').join(', ');
    // ignore: avoid_print
    print('DEM $name: ${ticks * step.inMilliseconds ~/ 1000} giây, $ticks nhịp, khung hình $frames, dựng lại $total, vẽ lại $paints | $top');
  }

  testWidgets('đếm', (t) async {
    await start(t);
    await native(t, state(1000));
    await t.pump(const Duration(milliseconds: 50));
    await native(t, state(1500));
    await t.pump(const Duration(milliseconds: 500));
    // nút đang hiện: dừng phim để nút không tự ẩn rồi vẫn cho vị trí chạy
    final g = await t.createGesture(kind: PointerDeviceKind.mouse);
    await g.addPointer(location: const Offset(700, 400));
    await g.moveTo(const Offset(710, 410));
    await t.pump(const Duration(milliseconds: 500));
    var n = 0;
    Future<void> shown(int ms) async {
      if (ms ~/ 1000 != n) {
        n = ms ~/ 1000;
        await g.moveTo(Offset(700 + (n % 2).toDouble(), 400));
      }
      mpv(ms);
    }

    await count(t, 'hiện, mpv 100 ms', 600, const Duration(milliseconds: 100), shown);
    await count(t, 'hiện, mpv 24 hình/giây', 1440, const Duration(microseconds: 41667), shown, from: 100000);
    await t.pump(const Duration(seconds: 5));
    await t.pump(const Duration(seconds: 1));
    await count(t, 'ẩn, mpv 100 ms', 600, const Duration(milliseconds: 100), mpv, from: 200000);
    await count(t, 'ẩn, mpv 24 hình/giây', 1440, const Duration(microseconds: 41667), mpv, from: 300000);
    await count(t, 'ẩn, Media3 500 ms', 120, const Duration(milliseconds: 500), (ms) => native(t, state(ms)), from: 400000);
    await count(t, 'hiện / ẩn 10 lần', 20, const Duration(milliseconds: 500), (ms) async {
      await g.moveTo(ms ~/ 500 % 2 == 0 ? const Offset(702, 402) : const Offset(703, 403));
      if (ms ~/ 500 % 2 == 1) await g.removePointer(); else await g.addPointer(location: const Offset(702, 402));
    }, from: 500000);
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(minutes: 1));
  });
}
