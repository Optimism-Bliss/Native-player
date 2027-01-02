import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart' show PlayerState;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:torbox_strm_player/bridge.dart';
import 'package:torbox_strm_player/player/hdr/hdr_service.dart';
import 'package:torbox_strm_player/player/media_controls.dart';
import 'package:torbox_strm_player/player/page_link.dart';
import 'package:torbox_strm_player/player/playback_controller.dart';
import 'package:torbox_strm_player/player/player_host.dart';
import 'package:torbox_strm_player/player/player_settings.dart';

import 'playback_controller_test.dart' show FakeNative;

class _Film extends PlaybackController {
  _Film({required super.request, required super.onProgress, required super.page});

  /// What the picture was told; Media3, behind these tests, has no such thing.
  final picture = <String>[];
  bool silent = false;

  @override
  Future<bool> soundOnly(bool on) async {
    if (on && silent) return false;
    picture.add(on ? 'off' : 'on');
    return true;
  }
}

void main() {
  QueueItem item(int i) => QueueItem(key: 'e$i', url: Uri.parse('https://s.example/s/ep$i.mkv'), title: 'Phim · Tập $i');
  const channel = MethodChannel('torboxstrm/controls');
  final told = <MethodCall>[];
  late FakeNative native;
  late _Film c;
  late MediaControls m;

  Future<void> open(WidgetTester t, {bool hidden = false, String? poster}) async {
    SharedPreferences.setMockInitialValues({});
    HdrService.resetForTest();
    PlaybackController.resetForTest();
    PlayerSettings.lockControls = LockControls.full;
    native = FakeNative(t.binding.defaultBinaryMessenger);
    told.clear();
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      told.add(call);
      return null;
    });
    PlayerHost.shared = await PlayerHost.createMedia3();
    c = _Film(
      request: PlayRequest(queue: [item(1), item(2)], index: 0, start: Duration.zero, title: 'Phim', poster: poster),
      onProgress: (_, _, _) {},
      page: PageLink(incoming: const Stream.empty(), send: (_) async {}),
    );
    await c.init();
    await t.pump(const Duration(milliseconds: 10));
    m = MediaControls(c, onPlay: () => c.player.play(), fetch: (_) async => Uint8List.fromList([1, 2]), hidden: hidden);
    await t.pump(const Duration(milliseconds: 150));
    native.log.clear();
  }

  Future<void> close(WidgetTester t) async {
    m.close();
    await c.dispose();
    await t.pump(const Duration(minutes: 1));
  }

  test('what is shown', () {
    final r = PlayRequest(queue: [item(1), item(2)], index: 0, start: Duration.zero, title: 'Phim');
    const s = PlayerState(playing: true, position: Duration(seconds: 5), duration: Duration(minutes: 50));
    final a = MediaControls.describe(r, 0, s);
    expect((a['title'], a['show'], a['position'], a['duration'], a['next'], a['previous']), ('Phim · Tập 1', '', 5000, 3000000, true, false));
    final other = PlayRequest(queue: [item(1)], index: 0, start: Duration.zero, title: 'Tên khác');
    expect(MediaControls.describe(other, 0, s)['show'], 'Tên khác');
    final b = MediaControls.describe(other, 0, s, hideTitle: true);
    expect((b['title'], b['show']), ('Đang phát', ''));
  });

  test('posters from TMDB only', () {
    expect('${MediaControls.posterUrl('/aBc12.jpg')}', 'https://image.tmdb.org/t/p/w342/aBc12.jpg');
    for (final p in [null, '', 'local:x.jpg', 'https://pics.example/a.jpg', '/api/img/x.jpg', '//evil.example/a.jpg']) {
      expect(MediaControls.posterUrl(p), isNull);
    }
  });

  testWidgets('app on screen: the buttons do what they say, the picture stays', (t) async {
    await open(t, poster: '/a.jpg');
    expect([for (final x in told) x.method], ['show', 'poster']);
    await m.onCall('pause');
    await m.onCall('toggle');
    await t.pump(const Duration(milliseconds: 10));
    await m.onCall('seek', {'ms': 90000});
    await m.onCall('back');
    await t.pump(const Duration(seconds: 1)); // two jumps in a row: the second one a moment later
    expect(native.log, ['pause', 'play', 'seek @90', 'seek @80']);
    expect(c.picture, isEmpty);
    await m.onCall('previous'); // first episode
    expect(c.index.value, 0);
    await m.onCall('next');
    expect(c.index.value, 1);
    await close(t);
    expect(told.last.method, 'hide');
  });

  testWidgets('locked: sound only, and the picture is back with the app', (t) async {
    await open(t);
    m.onLifecycle(AppLifecycleState.hidden);
    m.onLifecycle(AppLifecycleState.paused);
    expect(c.picture, isEmpty);
    await m.onCall('pause');
    await m.onCall('play');
    await t.pump(const Duration(milliseconds: 10));
    expect(c.picture, ['off']);
    expect(native.log, ['pause', 'play']);
    m.onLifecycle(AppLifecycleState.hidden);
    expect(c.picture, ['off']);
    m.onLifecycle(AppLifecycleState.inactive);
    m.onLifecycle(AppLifecycleState.resumed);
    expect(c.picture, ['off', 'on']);
    await close(t);
  });

  testWidgets('locked: a film without sound stays stopped', (t) async {
    await open(t, hidden: true);
    c.silent = true;
    await m.onCall('pause');
    await m.onCall('play');
    await m.onCall('next');
    expect(native.log, ['pause']);
    expect(c.index.value, 0);
    await close(t);
  });

  testWidgets('title hidden or controls off, changed while the film is open', (t) async {
    await open(t, poster: '/a.jpg');
    told.clear();
    PlayerSettings.lockControls = LockControls.untitled;
    MediaControls.refresh();
    await t.pump(const Duration(milliseconds: 150));
    expect([for (final x in told) x.method], ['show', 'poster']);
    expect((told[0].arguments as Map)['title'], 'Đang phát');
    expect(told[1].arguments, isNull);
    PlayerSettings.lockControls = LockControls.off;
    MediaControls.refresh();
    await t.pump(const Duration(milliseconds: 150));
    expect(told.last.method, 'hide');
    PlayerSettings.lockControls = LockControls.full;
    await close(t);
  });
}
