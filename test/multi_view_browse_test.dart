import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iconsax_plus/iconsax_plus.dart';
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
}

class FakeBrowser implements PageBrowser {
  @override
  bool available = true;
  String? what;
  void Function(PlayRequest)? picked;
  Rect? at;

  @override
  void begin(String w, void Function(PlayRequest request) onPicked) {
    what = w;
    picked = onPicked;
  }

  @override
  void place(Rect? r) => at = r;
  @override
  void end() {
    what = null;
    picked = null;
    at = null;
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

  testWidgets('C opens the page over its own tile; ▶ there plays in that tile, the others go on', (t) async {
    await start(t);
    await press(t, LogicalKeyboardKey.digit4);
    await press(t, LogicalKeyboardKey.keyC);
    expect(browser.what, 'ô 4');
    final r = browser.at!;
    expect(r.left, greaterThanOrEqualTo(960));
    expect(r.top, greaterThanOrEqualTo(540 + 40 * 1.5), reason: 'the small bar above it stays visible');
    expect(r.right, lessThanOrEqualTo(1920));
    expect(r.bottom, lessThanOrEqualTo(1080));
    expect(r.width, greaterThan(900));
    expect([for (final p in players) p.state.playing], [true, true, true, false]);

    browser.picked!(PlayRequest(queue: [film('x'), film('y')], index: 1, start: const Duration(seconds: 65)));
    await t.pump();
    await t.pump();
    expect(players[3].log, ['d @0', 'y @65']);
    expect(closed, ['film-d']);
    expect(browser.what, isNull);
    expect([for (final p in players) p.state.playing], [true, true, true, true]);
    expect([for (final p in players.take(3)) p.log.length], [1, 1, 1]);
    await stop(t);
  });

  testWidgets('giving up goes on with the film that was there', (t) async {
    await start(t);
    await press(t, LogicalKeyboardKey.keyC);
    expect(players[0].state.playing, isFalse);
    await press(t, LogicalKeyboardKey.escape);
    expect(browser.what, isNull);
    expect(players[0].state.playing, isTrue);
    expect(players[0].log, ['a @0']);
    expect(find.byType(MultiViewScreen), findsOneWidget);
    await stop(t);
  });

  testWidgets('the page can fill the window, and steps aside for a list of the app', (t) async {
    await start(t);
    await press(t, LogicalKeyboardKey.keyC);
    final small = browser.at!;
    await t.tap(find.byIcon(IconsaxPlusLinear.maximize_4));
    await t.pump();
    await t.pump();
    expect(browser.at!.width, greaterThan(small.width * 1.9));
    await t.tap(find.byIcon(IconsaxPlusLinear.minus_square));
    await t.pump();
    await t.pump();
    expect(browser.at, small);
    await press(t, LogicalKeyboardKey.digit2);
    await press(t, LogicalKeyboardKey.keyA);
    page.add(Alternatives(key: 'film-b', library: [AltOption(label: 'bản 4K', url: Uri.parse('https://s.example/s/b4k'), library: true)]));
    await t.pumpAndSettle();
    expect(browser.at, isNull, reason: 'the page is a window above everything Flutter draws');
    await t.tap(find.textContaining('bản 4K'));
    await t.pumpAndSettle();
    expect(browser.at, small);
    expect(players[1].log.last, startsWith('b4k'));
    await stop(t);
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
