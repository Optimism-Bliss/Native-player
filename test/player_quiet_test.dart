// ignore_for_file: invalid_use_of_protected_member
import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show debugOnRebuildDirtyWidget;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:torbox_strm_player/bridge.dart';
import 'package:torbox_strm_player/player/hdr/hdr_service.dart';
import 'package:torbox_strm_player/player/playback_controller.dart';
import 'package:torbox_strm_player/player/player_host.dart';
import 'package:torbox_strm_player/player/player_screen.dart';

/// What a playing film costs the app itself: the player tells its position with every picture, and that must not become
/// a frame (or a rebuilt screen) each time.
void main() {
  late PlayerHost host;

  /// The player says where it is, as libmpv does.
  void at(int ms) {
    final p = host.player.platform!;
    p.state = p.state.copyWith(position: Duration(milliseconds: ms));
    p.positionController.add(Duration(milliseconds: ms));
  }

  Future<void> native(WidgetTester t, Map<String, Object?> state) => t.binding.defaultBinaryMessenger.handlePlatformMessage(
    'torboxstrm/media3',
    const StandardMethodCodec().encodeMethodCall(MethodCall('state', state)),
    (_) {},
  );

  Future<void> start(WidgetTester t) async {
    SharedPreferences.setMockInitialValues({});
    HdrService.resetForTest();
    PlaybackController.resetForTest();
    for (final c in ['torboxstrm/media3', 'torboxstrm/hdr', 'window_manager']) {
      t.binding.defaultBinaryMessenger.setMockMethodCallHandler(MethodChannel(c), (call) async => call.method == 'create' ? true : null);
    }
    t.view.physicalSize = const Size(2560, 1440);
    t.view.devicePixelRatio = 1.5;
    addTearDown(t.view.reset);
    PlayerHost.shared = host = await PlayerHost.createMedia3();
    await t.pumpWidget(
      MaterialApp(
        home: PlayerScreen(
          request: PlayRequest(
            queue: [QueueItem(key: 'film-aaaa', url: Uri.parse('https://s.example/s/a.mkv'), title: 'Phim')],
            index: 0,
            start: Duration.zero,
          ),
          onProgress: (_, _, _) {},
          onClosed: (_) {},
        ),
      ),
    );
    for (var i = 0; i < 10; i++) {
      await t.pump(const Duration(milliseconds: 20));
    }
    await native(t, {'position': 1000, 'duration': 7200000, 'playing': true, 'buffering': false, 'width': 1920, 'height': 1080});
    await t.pump(const Duration(milliseconds: 500));
  }

  Future<void> stop(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(minutes: 1));
  }

  /// Plays [seconds] at 24 pictures a second from [from]; the frames that were asked for meanwhile.
  Future<int> play(WidgetTester t, int seconds, {required int from}) async {
    var frames = 0;
    for (var i = 1; i <= seconds * 24; i++) {
      at(from * 1000 + i * 1000 ~/ 24);
      await t.idle();
      if (t.binding.hasScheduledFrame) frames++;
      await t.pump(const Duration(microseconds: 41667));
    }
    return frames;
  }

  testWidgets('controls hidden: the film goes on without one frame of ours; shown again they are up to date at once', (t) async {
    await start(t);
    await t.pump(const Duration(seconds: 5));
    await t.pump(const Duration(seconds: 1));
    expect(await play(t, 20, from: 100), 0);
    expect(find.text('2:00'), findsNothing);

    final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: const Offset(700, 400));
    await mouse.moveTo(const Offset(710, 400));
    await t.pump();
    expect(find.text('02:00'), findsOneWidget);
    expect(find.text('-1:58:00'), findsOneWidget);
    await stop(t);
  });

  testWidgets('controls shown: a few frames a second, and only when something on them changes', (t) async {
    await start(t);
    final rebuilt = <Type>{};
    debugOnRebuildDirtyWidget = (e, _) => rebuilt.add(e.widget.runtimeType);
    final frames = await play(t, 3, from: 100);
    debugOnRebuildDirtyWidget = null;
    expect(frames, lessThanOrEqualTo(4 * 3));
    expect(find.text('01:43'), findsOneWidget);
    expect(rebuilt, isNot(contains(PlayerScreen)));
    await stop(t);
  });

  testWidgets('showing and hiding the controls leaves the screen behind them alone', (t) async {
    await start(t);
    final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: const Offset(700, 400));
    final rebuilt = <Type, int>{};
    debugOnRebuildDirtyWidget = (e, _) => rebuilt.update(e.widget.runtimeType, (n) => n + 1, ifAbsent: () => 1);
    for (var i = 0; i < 4; i++) {
      await mouse.moveTo(Offset(700.0 + i, 400));
      await t.pump(const Duration(milliseconds: 500));
      await t.pump(const Duration(seconds: 5));
      await t.pump(const Duration(seconds: 1));
    }
    debugOnRebuildDirtyWidget = null;
    expect(rebuilt, isNot(contains(PlayerScreen)));
    expect(rebuilt[IconButton], isNull);
    await stop(t);
  });
}
