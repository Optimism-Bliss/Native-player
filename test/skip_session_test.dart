import 'dart:async';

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
import 'package:torbox_strm_player/player/watch_sync.dart';

import 'playback_controller_test.dart' show FakeNative;

/// The server: what it knows, and what it was told.
class _Server extends WatchTarget {
  _Server(this.answer) : super(url: Uri.parse('https://s.example/api/watch/report'), token: 't');
  Map<String, Object?>? Function(Uri to) answer;

  /// Holds back what it is told until then.
  Completer<void>? slow;
  final List<Uri> asked = [];
  final List<Object?> told = [];

  @override
  Future<({int status, Object? json})?> call(Uri to, {Object? body, bool read = false}) async {
    if (!to.path.endsWith('/skip')) return (status: 200, json: null); // progress reports
    (body == null ? asked.add(to) : told.add(body));
    if (body != null) await slow?.future;
    final a = answer(to);
    return a == null ? null : (status: 200, json: a);
  }
}

/// The real controller with a player played by the test; episodes of 50 minutes, marks kept for the show.
void main() {
  late FakeNative native;

  void show(
    String name,
    Future<void> Function(WidgetTester t, PlaybackController c, SkipSession s) body, {
    String? marks = '{"ie":90,"ol":100}',
    _Server? server,
    String group = 'bo',
    String? spec,
  }) => testWidgets(name, (t) async {
    SharedPreferences.setMockInitialValues({'skip_marks:bo': ?marks});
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
        queue: [for (var i = 1; i <= 2; i++) QueueItem(key: 'e$i', url: Uri.parse('https://s.example/s/ep$i.mkv'), title: 'Tập $i', mid: 'tmdb|tv|9|s1e$i', spec: spec)],
        index: 0,
        start: Duration.zero,
        group: group,
        watch: server,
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

  show('the last half minute offers the next episode, marks or not', marks: null, (t, c, s) async {
    await native.playTo(50 * 60 - 31);
    await t.pump();
    expect(s.next.value, isNull);
    await native.playTo(50 * 60 - 30);
    await t.pump();
    expect(s.next.value, const NextOffer('Tập 2', Duration(seconds: 30)));
    await native.playTo(50 * 60 - 12);
    await t.pump();
    expect(s.next.value, const NextOffer('Tập 2', Duration(seconds: 12)));
    await native.playTo(60);
    await t.pump();
    expect(s.next.value, isNull, reason: 'gone back in the episode');
    await c.next();
    await t.pump(const Duration(milliseconds: 10));
    await native.playTo(50 * 60 - 12);
    await t.pump();
    expect(s.next.value, isNull, reason: 'the last one of the list');
  });

  show('staying with the episode: the offer goes, and nothing follows by itself', marks: null, (t, c, s) async {
    await native.playTo(50 * 60 - 12);
    await t.pump();
    s.stay();
    await native.playTo(50 * 60 - 11);
    await t.pump();
    expect(s.next.value, isNull);
    await native.playTo(50 * 60);
    await native.end();
    await t.pump(const Duration(seconds: 1));
    expect(c.index.value, 0);
    await c.next();
    expect(c.stayHere, isFalse, reason: 'said of that episode only');
  });

  show('no offer when the next episode would not start by itself', marks: null, (t, c, s) async {
    PlayerSettings.autoNext = false;
    await native.playTo(50 * 60 - 12);
    await t.pump();
    expect(s.next.value, isNull);
    PlayerSettings.autoNext = true;
    WatchGuard.instance.sleepAfterEpisode();
    await native.playTo(50 * 60 - 11);
    await t.pump();
    expect(s.next.value, isNull);
    WatchGuard.instance.sleepIn(null);
  });

  show('the offer takes the place of the button that does the same', (t, c, s) async {
    await native.playTo(50 * 60 - 60);
    await t.pump();
    expect(s.current.value?.kind, SkipKind.outro);
    await native.playTo(50 * 60 - 20);
    await t.pump();
    expect((s.current.value, s.next.value?.left.inSeconds), (null, 20));
  });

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

  Map<String, Object?> parts(num intro, num? outro, {Object? marks}) => {
    'marks': marks,
    'segments': [
      {'kind': 'intro', 'start': 0, 'end': intro},
      if (outro != null) {'kind': 'outro', 'start': outro, 'end': null},
    ],
  };
  Future<String?> kept() async => (await SharedPreferences.getInstance()).getString('skip_marks:bo');

  final each = _Server((to) => to.queryParameters['mid']!.endsWith('e1') ? parts(120, 2900) : parts(60, null));
  show('no chapters, no marks: the times of the server, asked for each episode', marks: null, server: each, (t, c, s) async {
    PlayerSettings.autoSkip = true;
    expect(each.asked.single.path, '/api/watch/skip');
    await native.playTo(5);
    await t.pump(const Duration(milliseconds: 10));
    expect(native.log.last, 'seek @120');
    expect(s.community, hasLength(2));
    await c.next();
    await t.pump(const Duration(milliseconds: 10));
    await native.playTo(5);
    await t.pump(const Duration(milliseconds: 10));
    // not known to fit this file: offered, not done
    expect(s.label(s.current.value!), 'Bỏ qua mở đầu');
    expect(native.log.last, isNot('seek @60'));
    expect(each.told, isEmpty);
  });

  final old = _Server((_) => parts(120, 2900));
  show('marks set before the server kept them are sent to it', server: old, (t, c, s) async {
    expect(old.told, [
      {'mid': 'tmdb|tv|9|s1e1', 'ie': 90, 'ol': 100},
    ]);
    expect(s.marks.introEnd, const Duration(seconds: 90));
  });

  final other = _Server((_) => parts(120, 2900, marks: {'ie': 75}));
  show('marks set on another device are used and kept here', server: other, (t, c, s) async {
    expect(s.marks.introEnd, const Duration(seconds: 75));
    expect(await kept(), '{"ie":75}');
    expect(other.told, isEmpty);
    await s.mark(const SkipMarks());
    expect(other.told, [
      {'mid': 'tmdb|tv|9|s1e1'},
    ]);
    expect(await kept(), isNull);
  });

  final once = _Server((_) => null);
  once.answer = (_) => parts(120, 2900, marks: once.told.isEmpty ? null : {'ie': 90, 'ol': 100});
  show('sent once, not again with every episode', marks: '{"ie":90,"ol":100,"u":1}', server: once, (t, c, s) async {
    await c.next();
    await t.pump(const Duration(milliseconds: 10));
    expect((once.asked.length, once.told.length), (2, 1));
  });

  final slow = _Server((_) => parts(120, 2900, marks: {'ie': 75}));
  show('marked twice in a row, closed before the answer: the last marks win and are not lost', marks: null, server: slow, (t, c, s) async {
    slow.slow = Completer();
    unawaited(s.mark(const SkipMarks(introEnd: Duration(seconds: 50))));
    await t.pump(const Duration(milliseconds: 10));
    unawaited(s.mark(const SkipMarks(introEnd: Duration(seconds: 55))));
    await t.pump(const Duration(milliseconds: 10));
    expect(await kept(), '{"ie":55,"u":1}');
    expect(slow.told, hasLength(1), reason: 'one call at a time');
    slow.slow!.complete();
    await t.pump(const Duration(milliseconds: 10));
    expect(slow.told.last, {'mid': 'tmdb|tv|9|s1e1', 'ie': 55});
    expect(await kept(), '{"ie":55}');
  });

  final lost = _Server((_) => null);
  show('the server could not be told: tried again with the next episode', marks: null, server: lost, (t, c, s) async {
    await s.mark(const SkipMarks(introEnd: Duration(seconds: 50)));
    lost
      ..told.clear()
      ..answer = (_) => parts(120, 2900, marks: {'ie': 75});
    await c.next();
    await t.pump(const Duration(milliseconds: 10));
    expect(lost.told.single, {'mid': 'tmdb|tv|9|s1e2', 'ie': 50});
    expect((s.marks.introEnd, await kept()), (const Duration(seconds: 50), '{"ie":50}'));
  });

  final outside = _Server((_) => parts(120, 2900, marks: {'ie': 75}));
  show('an episode from outside the library: known by its number', marks: null, group: '', spec: 'tv:9:1:1', server: outside, (t, c, s) async {
    expect(outside.asked.single.queryParameters['spec'], 'tv:9:1:1');
    expect((s.canMark, s.marks.introEnd), (true, const Duration(seconds: 75)));
  });
  final film = _Server((_) => parts(120, 2900));
  show('a film is not asked about', marks: null, group: '', spec: 'movie:9', server: film, (t, c, s) async {
    expect((s.canMark, film.asked.length), (false, 0));
  });

  final off = _Server((_) => null);
  show('no server: marks stay here and are sent the next time', server: off, (t, c, s) async {
    await s.mark(const SkipMarks(introEnd: Duration(seconds: 50)));
    expect(await kept(), '{"ie":50,"u":1}');
    off
      ..told.clear()
      ..answer = (_) => parts(120, 2900, marks: {'ie': 75});
    final again = SkipSession(c);
    await t.pump(const Duration(milliseconds: 10));
    expect(off.told.single, {'mid': 'tmdb|tv|9|s1e1', 'ie': 50});
    expect(await kept(), '{"ie":50}');
    again.dispose();
  });
}
