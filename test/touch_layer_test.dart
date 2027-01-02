import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:torbox_strm_player/player/swipe_seek.dart';
import 'package:torbox_strm_player/player/widgets/touch_layer.dart';

void main() {
  const film = Duration(minutes: 45), at = Duration(minutes: 10);

  test('a swipe over the whole width covers a tenth of the film, 1 to 5 minutes, and stays inside it', () {
    const s = SwipeSeek(from: at, duration: film);
    expect(s.target(400, 800), at + const Duration(seconds: 135));
    expect(s.target(-800, 800), at - const Duration(seconds: 270));
    expect(const SwipeSeek(from: Duration(minutes: 60), duration: Duration(hours: 3)).span, const Duration(minutes: 5));
    expect(const SwipeSeek(from: Duration.zero, duration: Duration(minutes: 2)).span, const Duration(minutes: 1));
    expect(const SwipeSeek(from: Duration.zero, duration: Duration(seconds: 20)).span, const Duration(seconds: 20));
    expect(const SwipeSeek(from: Duration(seconds: 5), duration: film).target(-800, 800), Duration.zero);
    expect(const SwipeSeek(from: Duration(minutes: 44, seconds: 50), duration: film).target(800, 800), film);
  });

  // the double tap recognizer waits a moment after every touch
  Future<void> settle(WidgetTester t) => t.pump(const Duration(milliseconds: 400));

  group('touch', () {
    late List<Duration> seeks;
    late List<bool> holds;
    late int taps, vertical, pinches;
    var playing = true;

    Future<void> pump(WidgetTester t, {bool swipeSeek = true, bool doubleTap = true}) async {
      seeks = [];
      holds = [];
      taps = vertical = pinches = 0;
      await t.pumpWidget(MaterialApp(
        home: TouchLayer(
          position: () => at,
          duration: () => film,
          playing: () => playing,
          swipeSeek: swipeSeek,
          onSeek: seeks.add,
          onHold: holds.add,
          onTap: () => taps++,
          onDoubleTapDown: doubleTap ? (_) {} : null,
          onScaleUpdate: (d) => d.pointerCount > 1 ? pinches++ : vertical++,
        ),
      ));
    }

    testWidgets('a tap waits for a second one only where a double tap means something', (t) async {
      await pump(t);
      await t.tapAt(const Offset(300, 300));
      await t.pump(const Duration(milliseconds: 100));
      expect(taps, 0);
      await settle(t);
      expect(taps, 1);
      await pump(t, doubleTap: false);
      await t.tapAt(const Offset(300, 300));
      await t.idle(); // no time passes
      expect(taps, 1);
      await settle(t);
    });

    testWidgets('horizontal swipe: shows the time, jumps once when the finger lifts', (t) async {
      await pump(t);
      final g = await t.startGesture(const Offset(300, 300));
      for (var i = 0; i < 10; i++) {
        await g.moveBy(const Offset(20, 1));
      }
      await t.pump();
      expect(find.textContaining('/ 45:00'), findsOneWidget);
      expect(seeks, isEmpty);
      await g.up();
      await t.pump();
      expect(seeks, hasLength(1));
      expect(seeks.single, greaterThan(at));
      expect(find.textContaining('/ 45:00'), findsNothing);
      expect(vertical, 0, reason: 'does not change volume as well');
      await settle(t);
    });

    testWidgets('the finger left over from a pinch neither seeks nor changes the volume', (t) async {
      await pump(t);
      final a = await t.startGesture(const Offset(300, 300));
      final b = await t.startGesture(const Offset(400, 300));
      for (var i = 0; i < 10; i++) {
        await a.moveBy(const Offset(-10, 0));
        await b.moveBy(const Offset(10, 0));
      }
      expect(pinches, greaterThan(0));
      final before = vertical;
      await b.up();
      for (var i = 0; i < 10; i++) {
        await a.moveBy(const Offset(20, 10));
      }
      await a.up();
      await t.pump();
      expect(seeks, isEmpty);
      expect(vertical, before);
      // the next touch is an ordinary one again
      final c = await t.startGesture(const Offset(300, 300));
      for (var i = 0; i < 10; i++) {
        await c.moveBy(const Offset(20, 1));
      }
      await c.up();
      await t.pump();
      expect(seeks, hasLength(1));
      await settle(t);
    });

    testWidgets('vertical swipe goes on to brightness / volume, also when it drifts sideways', (t) async {
      await pump(t);
      final g = await t.startGesture(const Offset(300, 200));
      for (var i = 0; i < 10; i++) {
        await g.moveBy(Offset(i < 4 ? 2 : 15, 20));
      }
      await g.up();
      await t.pump();
      expect(seeks, isEmpty);
      expect(vertical, greaterThan(0));
      await settle(t);
    });

    testWidgets('a second finger turns the swipe into a pinch', (t) async {
      await pump(t);
      final g = await t.startGesture(const Offset(300, 300));
      for (var i = 0; i < 6; i++) {
        await g.moveBy(const Offset(20, 0));
      }
      final h = await t.startGesture(const Offset(500, 300));
      for (var i = 0; i < 6; i++) {
        await h.moveBy(const Offset(20, 0));
      }
      await h.up();
      await g.up();
      await t.pump();
      expect(seeks, isEmpty);
      expect(pinches, greaterThan(0));
      await settle(t);
    });

    testWidgets('screen edges are left to the system; the switch turns it off', (t) async {
      await pump(t);
      await t.dragFrom(const Offset(5, 300), const Offset(200, 0));
      expect(seeks, isEmpty);
      await settle(t);
      await pump(t, swipeSeek: false);
      await t.dragFrom(const Offset(300, 300), const Offset(200, 0));
      expect(seeks, isEmpty);
      await settle(t);
    });

    testWidgets('held finger: 2x until it is let go', (t) async {
      await pump(t);
      final g = await t.startGesture(const Offset(300, 300));
      await t.pump(const Duration(milliseconds: 600));
      expect(holds, [true]);
      expect(find.text('Đang phát 2×'), findsOneWidget);
      await g.up();
      await t.pump();
      expect(holds, [true, false]);
      expect(taps, 0);
    });

    testWidgets('held while paused: nothing; player closed while held: speed goes back', (t) async {
      playing = false;
      await pump(t);
      await t.longPressAt(const Offset(300, 300));
      expect(holds, isEmpty);
      playing = true;
      final g = await t.startGesture(const Offset(300, 300));
      await t.pump(const Duration(milliseconds: 600));
      await t.pumpWidget(const SizedBox());
      expect(holds, [true, false]);
      await g.up();
    });
  });

  testWidgets('locked: a tap only shows the button, the button unlocks', (t) async {
    var unlocked = 0;
    await t.pumpWidget(MaterialApp(home: Scaffold(body: LockLayer(onUnlock: () => unlocked++))));
    await t.pump(const Duration(seconds: 4));
    expect(find.text('Mở khoá màn hình'), findsNothing);
    await t.tapAt(const Offset(100, 100));
    await t.pump();
    expect(unlocked, 0);
    await t.tap(find.text('Mở khoá màn hình'));
    expect(unlocked, 1);
    await t.pumpWidget(const SizedBox());
  });
}
