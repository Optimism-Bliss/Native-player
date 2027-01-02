import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:torbox_strm_player/bridge.dart';
import 'package:torbox_strm_player/player/hdr/hdr_service.dart';
import 'package:torbox_strm_player/player/page_link.dart';
import 'package:torbox_strm_player/player/playback_controller.dart';
import 'package:torbox_strm_player/player/player_host.dart';
import 'package:torbox_strm_player/player/subtitle_match.dart';
import 'package:torbox_strm_player/player/subtitle_shifts.dart';
import 'package:torbox_strm_player/player/widgets/subtitle_match_sheet.dart';

import 'playback_controller_test.dart' show FakeNative;

String _time(int s) => '${'${s ~/ 3600}'.padLeft(2, '0')}:${'${s ~/ 60 % 60}'.padLeft(2, '0')}:${'${s % 60}'.padLeft(2, '0')},000';

/// Line n is said at n·10 s.
final srt = [for (var i = 0; i < 300; i++) '${i + 1}\n${_time(i * 10)} --> ${_time(i * 10 + 3)}\n<i>Câu số $i</i>\n'].join('\n');

void main() {
  group('lines', () {
    test('plain text on one line; ASS effects of one line count once', () {
      final l = linesToPick('1\n00:00:01,000 --> 00:00:02,000\n{\\an8}<i>Xin</i>\n<font color="#fff">chào</font>\n\n2\n00:00:05,000 --> 00:00:06,000\n♪\n');
      expect([for (final c in l) c.text], ['Xin chào', '♪']);
      final ass = linesToPick(
        '[Script Info]\n[Events]\nFormat: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text\n'
        'Dialogue: 0,0:00:01.00,0:00:01.04,D,,0,0,0,,{\\fad(1,2)}Tựa phim\n'
        'Dialogue: 0,0:00:01.04,0:00:01.08,D,,0,0,0,,Tựa phim\n'
        'Dialogue: 0,0:00:09.00,0:00:10.00,D,,0,0,0,,Tựa phim\n',
      );
      expect([for (final c in ass) (c.start.inMilliseconds, c.end.inMilliseconds)], [(1000, 1080), (9000, 10000)]);
      expect(linesToPick('không phải phụ đề'), isEmpty);
    });

    test('delay for a line, with the speed and delay in use', () {
      final lines = linesToPick(srt);
      final m = SubtitleMatch(lines: lines, heardAt: const Duration(milliseconds: 102400));
      expect(m.nearest, 10);
      expect(m.delayFor(lines[10]), const Duration(milliseconds: 2400));
      expect(m.delayFor(lines[11]), const Duration(milliseconds: -7600));
      final n = SubtitleMatch(lines: lines, heardAt: const Duration(milliseconds: 102400), scale: 1.001, delay: const Duration(milliseconds: 12000));
      expect(n.nearest, 9);
      expect(n.delayFor(lines[10]), const Duration(milliseconds: 2300));
      expect(n.changeFor(lines[10]), const Duration(milliseconds: -9700));
    });

    test('shift as text', () {
      expect(formatShift(const Duration(milliseconds: 2400)), '+2,4 s');
      expect(formatShift(const Duration(milliseconds: -12340)), '−12,3 s');
      expect(formatShift(const Duration(milliseconds: -20)), '+0,0 s');
    });
  });

  group('sheet', () {
    late FakeNative native;
    late PlaybackController c;

    Future<void> open(WidgetTester t, {Size size = const Size(800, 360)}) async {
      t.view.physicalSize = size;
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      SharedPreferences.setMockInitialValues({});
      SubtitleShifts.forget();
      HdrService.resetForTest();
      PlaybackController.resetForTest();
      native = FakeNative(t.binding.defaultBinaryMessenger);
      PlayerHost.shared = await PlayerHost.createMedia3();
      c = PlaybackController(
        request: PlayRequest(
          queue: [QueueItem(key: 'e1', url: Uri.parse('https://s.example/s/ep1.mkv'), title: 'Tập 1')],
          index: 0,
          start: Duration.zero,
        ),
        onProgress: (_, _, _) {},
        page: PageLink(incoming: const Stream.empty(), send: (_) async {}),
      );
      await c.init();
      await t.pump(const Duration(milliseconds: 10));
      await c.loadLocalSubtitle('a.srt', utf8.encode(srt));
      await t.pump(const Duration(milliseconds: 10));
      await native.playTo(1002);
      await t.pump(const Duration(milliseconds: 10));
      late BuildContext at;
      await t.pumpWidget(MaterialApp(home: Scaffold(body: Builder(builder: (context) {
        at = context;
        return const SizedBox.expand();
      }))));
      expect(c.canMatchSubtitle, isTrue);
      showSubtitleMatchSheet(at, c);
      await t.pumpAndSettle();
    }

    Future<void> close(WidgetTester t) async {
      await c.dispose();
      await t.pump(const Duration(minutes: 1));
    }

    testWidgets('heard, picked: the film waits, the subtitle moves, the film goes on from just before', (t) async {
      await open(t);
      native.log.clear();
      await t.tap(find.text('Vừa nghe một câu'));
      await t.pumpAndSettle();
      expect(native.log, ['pause']);
      // the line due now is in view on a phone on its side
      expect(find.text('Câu số 100').hitTestable(), findsOneWidget);
      await t.tap(find.text('Câu số 99'));
      await t.pumpAndSettle();
      // heard at 1002 s less the reaction, 990 s in the file; up to a second of real time may have gone by since
      expect(native.subDelays.last, inInclusiveRange(11800, 12800));
      expect(native.log, ['pause', anyOf('seek @999', 'seek @1000'), 'play']);
      expect(c.notice.value, startsWith('Độ trễ phụ đề: +1'));
      await close(t);
    });

    testWidgets('closed without picking: nothing moves and the film goes on', (t) async {
      await open(t);
      native.log.clear();
      native.subDelays.clear();
      await t.tap(find.text('Vừa nghe một câu'));
      await t.pumpAndSettle();
      await t.tap(find.text('Nghe câu khác'));
      await t.pumpAndSettle();
      expect(native.log, ['pause', 'play']);
      await t.tap(find.text('Vừa nghe một câu'));
      await t.pumpAndSettle();
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      expect(native.log, ['pause', 'play', 'pause', 'play']);
      expect(native.subDelays, isEmpty);
      await close(t);
    });

    testWidgets('with a remote: OK marks the line, up / down and OK pick one', (t) async {
      await open(t, size: const Size(960, 540));
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await t.pumpAndSettle();
      expect(find.text('Bạn vừa nghe câu nào?'), findsOneWidget);
      await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await t.pumpAndSettle();
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await t.pumpAndSettle();
      expect(native.subDelays.last, inInclusiveRange(-8200, -7200));
      await close(t);
    });
  });
}
