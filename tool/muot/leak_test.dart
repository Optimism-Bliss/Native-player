// Tìm thứ chưa dispose / còn bị giữ sau khi đóng màn phát (bản thử riêng).
// ignore_for_file: invalid_use_of_protected_member, depend_on_referenced_packages
import 'dart:async';
import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:leak_tracker_flutter_testing/leak_tracker_flutter_testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:torbox_strm_player/bridge.dart';
import 'package:torbox_strm_player/player/hdr/hdr_service.dart';
import 'package:torbox_strm_player/player/multi_view_screen.dart';
import 'package:torbox_strm_player/player/page_link.dart';
import 'package:torbox_strm_player/player/playback_controller.dart';
import 'package:torbox_strm_player/player/player_host.dart';
import 'package:torbox_strm_player/player/player_screen.dart';
import 'package:torbox_strm_player/player/player_settings_screen.dart';
import 'package:torbox_strm_player/player/widgets/track_sheets.dart';
import 'package:torbox_strm_player/player/widgets/subtitle_style_sheet.dart';

class FakePlayer extends PlatformPlayer {
  FakePlayer() : super(configuration: const PlayerConfiguration());
  @override
  Future<void> open(Playable playable, {bool play = true}) async => state = state.copyWith(playing: play, duration: const Duration(hours: 1));
  @override
  Future<void> play() async => state = state.copyWith(playing: true);
  @override
  Future<void> pause() async => state = state.copyWith(playing: false);
  @override
  Future<void> setVolume(double volume) async {}
}

void main() {
  LeakTesting.enable();
  LeakTesting.settings = LeakTesting.settings.withTrackedAll().withCreationStackTrace();
  final nav = GlobalKey<NavigatorState>();

  Future<void> begin(WidgetTester t) async {
    SharedPreferences.setMockInitialValues({});
    HdrService.resetForTest();
    PlaybackController.resetForTest();
    for (final c in ['torboxstrm/media3', 'torboxstrm/hdr', 'window_manager', 'dev.fluttercommunity.plus/package_info']) {
      t.binding.defaultBinaryMessenger.setMockMethodCallHandler(MethodChannel(c), (call) async => call.method == 'create' ? true : null);
    }
    t.view.physicalSize = const Size(2560, 1440);
    t.view.devicePixelRatio = 1.5;
    addTearDown(t.view.reset);
    await t.pumpWidget(MaterialApp(navigatorKey: nav, home: const Scaffold(body: SizedBox())));
  }

  testWidgets('màn phát', (t) async {
    await begin(t);
    PlayerHost.shared = await PlayerHost.createMedia3();
    final remote = PlayerRemote();
    final incoming = StreamController<Object>.broadcast();
    unawaited(nav.currentState!.push(playerRoute(() => PlayerScreen(
      request: PlayRequest(queue: [QueueItem(key: 'film-aaaa', url: Uri.parse('https://s.example/s/a.mkv'), title: 'Phim')], index: 0, start: Duration.zero),
      page: PageLink(incoming: incoming.stream, send: (_) async {}),
      remote: remote,
      onProgress: (_, _, _) {},
      onClosed: (_) {},
    ))));
    for (var i = 0; i < 20; i++) {
      await t.pump(const Duration(milliseconds: 50));
    }
    final c = remote.controller!;
    final ctx = nav.currentContext!;
    final g = await t.createGesture(kind: PointerDeviceKind.mouse);
    await g.addPointer(location: const Offset(700, 400));
    await g.moveTo(const Offset(710, 400));
    await t.pump(const Duration(seconds: 1));
    unawaited(showSubtitleSheet(nav.currentState!.overlay!.context, c));
    await t.pump(const Duration(seconds: 1));
    await t.pump(const Duration(seconds: 1));
    nav.currentState!.pop();
    await t.pump(const Duration(seconds: 1));
    unawaited(showSubtitleStyleSheet(nav.currentState!.overlay!.context, null));
    await t.pump(const Duration(seconds: 1));
    nav.currentState!.pop();
    await t.pump(const Duration(seconds: 1));
    unawaited(PlayerSettingsScreen.open(ctx));
    await t.pump(const Duration(seconds: 1));
    nav.currentState!.pop();
    await t.pump(const Duration(seconds: 1));
    await g.removePointer();
    unawaited(PlayerScreen.closeOpen());
    for (var i = 0; i < 20; i++) {
      await t.pump(const Duration(milliseconds: 200));
    }
    expect(find.byType(PlayerScreen), findsNothing);
    unawaited(incoming.close());
    await t.pump(const Duration(minutes: 1));
  });

  testWidgets('xem nhiều ô', (t) async {
    await begin(t);
    MultiViewScreen.testPlayer = () => Player(platformPlayer: FakePlayer());
    unawaited(nav.currentState!.push(MaterialPageRoute<void>(builder: (_) => MultiViewScreen(
      items: [for (var i = 0; i < 4; i++) QueueItem(key: 'film-$i-aaaa', url: Uri.parse('https://s.example/s/$i'), title: 'Phim $i')],
      onProgress: (_, _, _) {},
      onClosed: (_) {},
    ))));
    await t.pump(const Duration(seconds: 2));
    await t.pump(const Duration(seconds: 2));
    nav.currentState!.pop();
    for (var i = 0; i < 20; i++) {
      await t.pump(const Duration(milliseconds: 200));
    }
    MultiViewScreen.testPlayer = null;
    await t.pump(const Duration(minutes: 1));
  });
}
