import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:torbox_strm_player/bridge.dart';
import 'package:torbox_strm_player/player/hdr/hdr_service.dart';
import 'package:torbox_strm_player/player/playback_controller.dart';
import 'package:torbox_strm_player/player/player_host.dart';
import 'package:torbox_strm_player/player/player_settings.dart';
import 'package:torbox_strm_player/player/skip_marks.dart';
import 'package:torbox_strm_player/player/skip_session.dart';
import 'package:torbox_strm_player/player/watch_guard.dart';

import 'playback_controller_test.dart' show FakeNative;

/// The real controller with a player played by the test; episodes of 50 minutes, marks kept for the show.
void main() {
  late FakeNative native;

  void show(String name, Future<void> Function(WidgetTester t, PlaybackController c, SkipSession s) body) => testWidgets(name, (t) async {
    SharedPreferences.setMockInitialValues({'skip_marks:bo': '{"ie":90,"ol":100}'});
    PlayerSettings.autoNext = true;
    PlayerSettings.autoSkip = false;
    PlayerSettings.askAfterHours = 3;
    HdrService.resetForTest();
    PlaybackController.resetForTest();
    WatchGuard.instance.resume();
    native = FakeNative(t.binding.defaultBinaryMessenger);
    PlayerHost.shared = await PlayerHost.createMedia3();
    final c = PlaybackController(
      request: PlayRequest(
        queue: [for (var i = 1; i <= 2; i++) QueueItem(key: 'e$i', url: Uri.parse('https://s.example/s/ep$i.mkv'), title: 'Tập $i')],
        index: 0,
        start: Duration.zero,
        group: 'bo',
      ),
      onProgress: (_, _, _) {},
    );
    await c.init();
    await t.pump(const Duration(milliseconds: 10));
    final s = SkipSession(c);
    await t.pump(const Duration(milliseconds: 10));
    await body(t, c, s);
    s.dispose();
    await c.dispose();
    await t.pump(const Duration(minutes: 1));
  }, timeout: const Timeout(Duration(seconds: 5)));

  show('the button is there during the opening and the ending; it skips / starts the next episode', (t, c, s) async {
    await native.playTo(20);
    await t.pump();
    expect(s.current.value?.kind, SkipKind.intro);
    await s.skip(s.current.value!);
    await t.pump();
    expect(native.log.last, 'seek @90');
    expect(s.current.value, isNull);
    await native.playTo(2950);
    await t.pump();
    expect(s.label(s.current.value!), 'Tập kế');
    await s.skip(s.current.value!);
    await t.pump(const Duration(milliseconds: 10));
    expect(c.index.value, 1);
    // last episode: nothing to go on to
    await native.playTo(2950);
    await t.pump();
    expect(s.current.value, isNull);
  });

  show('by itself: once per file, so that one can go back and watch it', (t, c, s) async {
    PlayerSettings.autoSkip = true;
    await native.playTo(5);
    await t.pump(const Duration(milliseconds: 10));
    expect(native.log.where((l) => l == 'seek @90'), hasLength(1));
    await native.playTo(10);
    await t.pump(const Duration(milliseconds: 10));
    expect(native.log.where((l) => l == 'seek @90'), hasLength(1));
    expect(s.current.value, isNotNull);
  });

  show('stop after this episode: neither the skipped ending nor the end of the file starts the next', (t, c, s) async {
    PlayerSettings.autoSkip = true;
    WatchGuard.instance.sleepAfterEpisode();
    await native.playTo(2950);
    await t.pump(const Duration(milliseconds: 10));
    expect(c.index.value, 0);
    await native.end();
    await t.pump(const Duration(seconds: 1));
    expect(c.index.value, 0);
    expect(WatchGuard.instance.stopped.value, GuardStop.episodeEnd);
    await c.next();
    await t.pump(const Duration(milliseconds: 10));
    await native.end();
    await t.pump(const Duration(seconds: 1));
    expect(WatchGuard.instance.sleepAtEnd.value, false);
  });
}
