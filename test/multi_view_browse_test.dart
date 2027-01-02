// ignore_for_file: invalid_use_of_protected_member
import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:torbox_strm_player/bridge.dart';
import 'package:torbox_strm_player/player/multi_view_screen.dart';
import 'package:torbox_strm_player/player/page_browser.dart';
import 'package:torbox_strm_player/player/page_link.dart';

/// A tile's player, played by the test.
class FakePlayer extends PlatformPlayer {
  FakePlayer() : super(configuration: const PlayerConfiguration());

  /// `a @65` = opened at 65 seconds.
  final log = <String>[];

  void at(Duration position, {Duration length = const Duration(hours: 1)}) =>
      state = state.copyWith(position: position, duration: length);

  /// What libmpv would tell.
  void tell({bool? playing, Duration? position}) {
    state = state.copyWith(playing: playing, position: position);
    if (playing != null) playingController.add(playing);
    if (position != null) positionController.add(position);
  }

  @override
  Future<void> open(Playable playable, {bool play = true}) async {
    final m = playable as Media;
    log.add('${Uri.parse(m.uri).pathSegments.last} @${m.start?.inSeconds ?? 0}');
    state = state.copyWith(playing: play, position: Duration.zero, duration: Duration.zero);
  }

  @override
  Future<void> play() async => state = state.copyWith(playing: true);
  @override
  Future<void> pause() async => state = state.copyWith(playing: false);
  @override
  Future<void> setVolume(double volume) async {}

  final seeks = <Duration>[];
  @override
  Future<void> seek(Duration duration) async => seeks.add(duration);
}

class FakeBrowser implements PageBrowser {
  @override
  bool available = true;
  String? what;
  void Function(PlayRequest)? picked;
  void Function()? closed;
  int ends = 0;

  @override
  void begin(String w, void Function(PlayRequest request) onPicked, void Function() onClosed) {
    what = w;
    picked = onPicked;
    closed = onClosed;
  }

  @override
  void end() {
    ends++;
    what = null;
    picked = closed = null;
  }
}

void main() {
  late List<FakePlayer> players;
  late FakeBrowser browser;
  late StreamController<Object> page;
  final sent = <Map<String, Object?>>[], closed = <String>[];

  QueueItem film(String n) => QueueItem(key: 'film-$n', url: Uri.parse('https://s.example/s/$n'), title: 'Phim $n');

  Future<void> start(WidgetTester t, {int tiles = 4}) async {
    t.view.physicalSize = const Size(1920, 1080);
    t.view.devicePixelRatio = 1.5;
    addTearDown(t.view.reset);
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('window_manager'), (_) async => true);
    players = [];
    MultiViewScreen.testPlayer = () {
      final p = FakePlayer();
      players.add(p);
      return Player(platformPlayer: p);
    };
    addTearDown(() => MultiViewScreen.testPlayer = null);
    browser = FakeBrowser();
    page = StreamController<Object>.broadcast();
    sent.clear();
    closed.clear();
    await t.pumpWidget(
      MaterialApp(
        home: MultiViewScreen(
          items: [for (var i = 0; i < tiles; i++) film('abcd'[i])],
          page: PageLink(incoming: page.stream, send: (m) async => sent.add(m)),
          browser: browser,
          onProgress: (_, _, _) {},
          onClosed: closed.add,
        ),
      ),
    );
    await t.pump();
  }

  Future<void> stop(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(minutes: 2));
  }

  Future<void> press(WidgetTester t, LogicalKeyboardKey k) async {
    await t.sendKeyEvent(k);
    await t.pump();
    await t.pump();
  }

  final note = find.textContaining('Đang chọn phim khác');

  testWidgets('C opens the page beside the player; ▶ there plays in that tile, all of them go on meanwhile', (t) async {
    await start(t);
    await press(t, LogicalKeyboardKey.digit4);
    await press(t, LogicalKeyboardKey.keyC);
    expect(browser.what, 'ô 4');
    expect([for (final p in players) p.state.playing], [true, true, true, true]);
    expect(t.getCenter(note).dx, greaterThan(640));
    expect(t.getCenter(note).dy, greaterThan(360));

    browser.picked!(PlayRequest(queue: [film('x'), film('y')], index: 1, start: const Duration(seconds: 65)));
    await t.pump();
    await t.pump();
    expect(players[3].log, ['d @0', 'y @65']);
    expect(closed, ['film-d']);
    expect(browser.what, isNull);
    expect(note, findsNothing);
    expect([for (final p in players) p.state.playing], [true, true, true, true]);
    expect([for (final p in players.take(3)) p.log.length], [1, 1, 1]);
    await stop(t);
  });

  testWidgets('four films playing with no bar over them draw nothing of ours; a film that stops shows it at once', (t) async {
    await start(t);
    for (final p in players) {
      p.at(const Duration(seconds: 5));
    }
    await t.pump(const Duration(seconds: 1));
    await t.pump(const Duration(seconds: 1));
    expect(find.byTooltip('Dừng'), findsNothing);
    var frames = 0;
    for (var i = 0; i < 100; i++) {
      for (final p in players) {
        p.tell(position: Duration(milliseconds: 5000 + i * 42));
      }
      await t.idle();
      if (t.binding.hasScheduledFrame) frames++;
      await t.pump(const Duration(milliseconds: 42));
    }
    expect(frames, 0);

    players[1].tell(playing: false, position: const Duration(minutes: 10));
    await t.idle();
    await t.pump();
    expect(find.byTooltip('Phát'), findsOneWidget);
    expect(find.text('10:00 / 1:00:00'), findsOneWidget);
    await stop(t);
  });

  test('a film larger than its tile is drawn at the size it is seen in, a smaller one at its own', () {
    (int, int)? size(int w, int h, double roomW, double roomH) => MultiViewScreen.drawSize(w, h, Size(roomW, roomH));
    expect(size(3840, 2160, 1280, 720), (1280, 720));
    expect(size(1920, 804, 1276, 716), (1276, 534));
    expect(size(1920, 1080, 1276, 716), (1272, 716)); // 1273 would sit half a pixel off the middle
    expect(size(1080, 1920, 1280, 720), (404, 720)); // held upright
    expect(size(1280, 720, 1280, 720), isNull);
    expect(size(640, 360, 1280, 720), isNull);
  });

  testWidgets('the time bar of a tile follows the finger, the film only now and then', (t) async {
    await start(t, tiles: 1);
    players[0]
      ..at(const Duration(seconds: 5))
      ..tell(playing: false);
    await t.pump(const Duration(seconds: 1));
    final bar = t.getRect(find.byType(Slider).first);
    final finger = await t.startGesture(bar.centerLeft + const Offset(40, 0));
    for (var i = 0; i < 40; i++) {
      await finger.moveBy(const Offset(10, 0));
      await t.pump(const Duration(milliseconds: 16));
    }
    final shown = t.widget<Slider>(find.byType(Slider).first).value;
    expect(shown, greaterThan(const Duration(minutes: 20).inMilliseconds));
    expect(players[0].seeks.length, inInclusiveRange(1, 3));
    await finger.up();
    await t.pump();
    expect(players[0].seeks.last.inMilliseconds, closeTo(shown, 2000));
    await stop(t);
  });

  testWidgets('giving up goes on with the film that was there', (t) async {
    await start(t);
    await press(t, LogicalKeyboardKey.keyC);
    await press(t, LogicalKeyboardKey.escape);
    expect(browser.what, isNull);
    expect(note, findsNothing);
    expect(players[0].state.playing, isTrue);
    expect(players[0].log, ['a @0']);
    expect(find.byType(MultiViewScreen), findsOneWidget);
    await stop(t);
  });

  testWidgets('the window closed by the viewer: nothing changes, and it can be opened again for another tile', (t) async {
    await start(t);
    await press(t, LogicalKeyboardKey.keyC);
    browser.closed!();
    await t.pump();
    expect(note, findsNothing);
    expect(browser.ends, 0, reason: 'it is closed already');
    expect([for (final p in players) p.log.length], [1, 1, 1, 1]);
    await press(t, LogicalKeyboardKey.digit2);
    await press(t, LogicalKeyboardKey.keyC);
    expect(browser.what, 'ô 2');
    // another tile while it is open: the pick moves there
    await press(t, LogicalKeyboardKey.digit3);
    await press(t, LogicalKeyboardKey.keyC);
    expect((browser.what, browser.ends), ('ô 3', 1));
    await t.tap(find.byTooltip('Thôi chọn'));
    await t.pump(const Duration(milliseconds: 400)); // a tile waits for a double tap
    expect((browser.what, browser.ends), (null, 2));
    await stop(t);
  });

  testWidgets('closing the player while picking brings the page back', (t) async {
    await start(t);
    await press(t, LogicalKeyboardKey.keyC);
    await stop(t);
    expect(browser.ends, 1);
  });

  testWidgets('no page to show: the search box, as before', (t) async {
    await start(t);
    browser.available = false;
    await press(t, LogicalKeyboardKey.keyC);
    expect(find.text('Đổi phim cho ô này'), findsOneWidget);
    expect(browser.what, isNull);
    await stop(t);
  });

  group('another source', () {
    const a = AltOption(label: 'nguồn A', token: 'ta', cached: false);
    AltUrl link(String key) => AltUrl(key: key, token: 'ta', url: Uri.parse('https://s.example/x/ta'));

    Future<void> pick(WidgetTester t) async {
      await press(t, LogicalKeyboardKey.keyA);
      page.add(const Alternatives(key: 'film-a', streams: [a]));
      await t.pumpAndSettle();
      await t.tap(find.textContaining('nguồn A'));
      await t.pumpAndSettle();
    }

    testWidgets('a link that takes nearly a minute is still used, at the place the film was at', (t) async {
      await start(t);
      players[0].at(const Duration(seconds: 600));
      await t.pump(const Duration(seconds: 1));
      await pick(t);
      await t.pump(const Duration(seconds: 55));
      page.add(link('film-a'));
      await t.pump();
      await t.pump();
      expect(players[0].log.last, 'ta @600');
      await stop(t);
    });

    testWidgets('not cached: asked first', (t) async {
      await start(t);
      await pick(t);
      page.add(const AltUrl(key: 'film-a', token: 'ta', error: 'CHƯA được cache', confirm: true));
      await t.pumpAndSettle();
      expect(find.text('CHƯA được cache'), findsOneWidget);
      expect(players[0].log.length, 1);
      await t.tap(find.text('Vẫn mở'));
      await t.pumpAndSettle();
      expect(sent.last, containsPair('confirm', true));
      page.add(link('film-a'));
      await t.pump();
      await t.pump();
      expect(players[0].log.last, startsWith('ta @'));
      await stop(t);
    });

    testWidgets('a link that comes after the tile took another film is dropped', (t) async {
      await start(t);
      await pick(t);
      await press(t, LogicalKeyboardKey.keyC);
      browser.picked!(PlayRequest(queue: [film('x')], index: 0, start: Duration.zero));
      await t.pump();
      page.add(link('film-a'));
      await t.pump();
      await t.pump();
      expect(players[0].log, ['a @0', 'x @0']);
      await stop(t);
    });
  });
}
