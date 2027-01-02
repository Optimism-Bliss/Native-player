import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:torbox_strm_player/player/skip_marks.dart' show Chapter;
import 'package:torbox_strm_player/player/widgets/progress_bar.dart';

void main() {
  testWidgets('TV remote: arrows move a preview, OK or a pause seeks', (tester) async {
    final seeks = <Duration>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 600,
              child: PlayerProgressBar(
                position: const Duration(minutes: 10),
                duration: const Duration(hours: 2),
                buffer: Duration.zero,
                buffering: false,
                onSeek: seeks.add,
              ),
            ),
          ),
        ),
      ),
    );
    final focus = Focus.of(tester.element(find.byType(MouseRegion).last));
    focus.requestFocus();
    await tester.pump();

    // two presses then a pause: one seek, 20 s ahead
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    expect(seeks, isEmpty);
    await tester.pump(const Duration(milliseconds: 800));
    expect(seeks, [const Duration(minutes: 10, seconds: 20)]);

    // back 10 s and OK at once
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    expect(seeks.last, const Duration(minutes: 9, seconds: 50));
    await tester.pump(const Duration(seconds: 1));
    expect(seeks.length, 2);
  });

  group('chapters', () {
    const film = Duration(hours: 1);
    final chapters = <Chapter>[
      (title: 'Mở đầu', start: Duration.zero),
      (title: 'Gặp lại nhau ở bến sông', start: const Duration(minutes: 15)),
      (title: '', start: const Duration(minutes: 30)),
      (title: 'Hồi kết', start: const Duration(minutes: 45)),
    ];

    Future<void> pump(WidgetTester t, List<Chapter> chapters) => t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 600,
              child: PlayerProgressBar(
                position: const Duration(minutes: 10),
                duration: film,
                buffer: Duration.zero,
                buffering: false,
                onSeek: (_) {},
                chapters: chapters,
              ),
            ),
          ),
        ),
      ),
    );

    testWidgets('the bubble names the one under the mouse, and stays inside the bar', (t) async {
      await pump(t, chapters);
      final bar = t.getRect(find.byType(PlayerProgressBar));
      final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: bar.center);
      Future<void> over(double fraction) async {
        await mouse.moveTo(Offset(bar.left + bar.width * fraction, bar.center.dy));
        await t.pump();
      }

      await over(1 / 3);
      final name = find.text('20:00 · Gặp lại nhau ở bến sông');
      expect(name, findsOneWidget);
      expect(t.getCenter(name).dx, closeTo(bar.left + 200, 1));
      await over(0.01);
      expect(t.getRect(find.text('00:36 · Mở đầu')).left, greaterThanOrEqualTo(bar.left));
      await over(0.999);
      expect(t.getRect(find.textContaining('Hồi kết')).right, lessThanOrEqualTo(bar.right));
      await over(0.6);
      expect(find.text('36:00'), findsOneWidget, reason: 'a chapter without a name: only the time');
    });

    test('marked where they start; many of them close together do not make a comb', () {
      expect(PlayerProgressBar.cuts(chapters, film, 600), [150, 300, 450]);
      final many = [for (var i = 0; i < 200; i++) (title: '$i', start: Duration(seconds: i * 18))];
      final cuts = PlayerProgressBar.cuts(many, film, 600);
      for (var i = 1; i < cuts.length; i++) {
        expect(cuts[i] - cuts[i - 1], greaterThanOrEqualTo(12));
      }
      expect(cuts.length, greaterThan(40));
      expect(cuts.first, greaterThanOrEqualTo(12));
      expect(cuts.last, lessThanOrEqualTo(588));
      expect(PlayerProgressBar.cuts(chapters, Duration.zero, 600), isEmpty);
    });
  });
}
