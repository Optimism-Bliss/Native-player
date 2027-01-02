import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:torbox_strm_player/bridge.dart';
import 'package:torbox_strm_player/player/embedded_lines.dart';
import 'package:torbox_strm_player/player/hdr/hdr_service.dart';
import 'package:torbox_strm_player/player/page_link.dart';
import 'package:torbox_strm_player/player/playback_controller.dart';
import 'package:torbox_strm_player/player/player_host.dart';
import 'package:torbox_strm_player/player/subtitle_shifts.dart';

import 'playback_controller_test.dart' show FakeNative;

/// mpv with the lines it has of a subtitle inside the film: start, end, text.
class FakeMpv implements SubtitleProbe {
  FakeMpv(this.pos, this.lines, {this.speed = 1, this.delay = 0});
  final double pos, speed;
  final List<(double, double, String)> lines;
  double delay;
  String visible = 'yes';
  bool wasHidden = true;
  int steps = 0;

  double get _at => (pos - delay) / speed;
  Iterable<(double, double, String)> get _on => lines.where((l) => l.$1 <= _at && _at < l.$2);

  @override
  Future<List<String>> props(List<String> names) async => [
    for (final n in names)
      switch (n) {
        'sub-delay' => delay.toStringAsFixed(6),
        'sub-speed' => '$speed',
        'sub-visibility' => visible,
        'time-pos' => '$pos',
        'sub-text' => _on.map((l) => l.$3).join('\n'),
        'sub-start' => _on.isEmpty ? '' : '${_on.first.$1}',
        'sub-end' => _on.isEmpty ? '' : '${_on.last.$2}',
        _ => '',
      },
  ];

  @override
  Future<void> setProps(Map<String, String> values) async {
    delay = double.parse(values['sub-delay'] ?? '$delay');
    visible = values['sub-visibility'] ?? visible;
  }

  @override
  Future<void> command(List<String> cmd) async {
    steps++;
    wasHidden &= visible == 'no';
    final next = cmd[1] == '1'
        ? lines.where((l) => l.$1 > _at).firstOrNull
        : lines.where((l) => l.$1 < _at && !_on.contains(l)).lastOrNull;
    if (next != null) delay = pos - (next.$1 + 0.01) * speed;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    SubtitleShifts.forget();
  });

  group('lines inside the film', () {
    const lines = [(8.0, 9.0, 'một'), (12.0, 16.0, 'A dài'), (14.0, 17.5, 'B chồng'), (20.0, 21.0, 'bốn'), (500.0, 501.0, 'xa')];

    test('those around the place it is stopped at, and everything is put back', () async {
      final mpv = FakeMpv(13.2, lines, delay: 0.5);
      final got = await readLinesAround(mpv);
      expect([for (final c in got) (c.start.inMilliseconds, c.text)], [(8000, 'một'), (12000, 'A dài'), (14000, 'B chồng'), (20000, 'bốn')]);
      expect((mpv.delay, mpv.visible, mpv.wasHidden), (0.5, 'yes', true));
    });

    test('with another speed; hidden ones stay hidden', () async {
      final mpv = FakeMpv(13.208, lines, speed: 1.04)..visible = 'no';
      final got = await readLinesAround(mpv);
      expect([for (final c in got) (c.start.inMilliseconds, c.text)], contains((20000, 'bốn')));
      expect(mpv.visible, 'no');
    });

    test('none, and no end to them', () async {
      expect(await readLinesAround(FakeMpv(50, const [])), isEmpty);
      final many = FakeMpv(50, [for (var i = 0; i < 1000; i++) (50 + i * 0.1, 50.05 + i * 0.1, 'c$i')]);
      expect((await readLinesAround(many, most: 20)).length, lessThanOrEqualTo(21));
    });

    test('pictures have no text', () {
      expect(isPictureSubtitle('hdmv_pgs_subtitle'), isTrue);
      expect(isPictureSubtitle('subrip'), isFalse);
      expect(isPictureSubtitle(null), isFalse);
    });
  });

  group('remembered', () {
    const two = SubtitleShift(delay: Duration(milliseconds: 2400));

    test('per film and subtitle, over a restart; back to zero is forgotten', () async {
      await SubtitleShifts.save('ep1', 'aio:x', two);
      await SubtitleShifts.save('ep1', 'aio:y', const SubtitleShift(scale: 1.001));
      await SubtitleShifts.flush();
      SubtitleShifts.forget();
      expect(await SubtitleShifts.of('ep1', 'aio:x'), two);
      expect(await SubtitleShifts.of('ep1', 'aio:y'), const SubtitleShift(scale: 1.001));
      expect(await SubtitleShifts.of('ep2', 'aio:x'), SubtitleShift.none);
      await SubtitleShifts.save('ep1', 'aio:x', SubtitleShift.none);
      await SubtitleShifts.flush();
      SubtitleShifts.forget();
      expect(await SubtitleShifts.of('ep1', 'aio:x'), SubtitleShift.none);
    });

    test('the oldest go first; a broken record is no record', () async {
      for (var i = 0; i <= SubtitleShifts.keep; i++) {
        await SubtitleShifts.save('f$i', 's', two);
      }
      await SubtitleShifts.flush();
      expect(await SubtitleShifts.of('f0', 's'), SubtitleShift.none);
      expect(await SubtitleShifts.of('f1', 's'), two);
      SharedPreferences.setMockInitialValues({'subtitle_shifts': '{"a'});
      SubtitleShifts.forget();
      expect(await SubtitleShifts.of('f1', 's'), SubtitleShift.none);
    });

    testWidgets('a film opens with the subtitle where it was left; another subtitle starts at zero', (t) async {
      Future<(FakeNative, PlaybackController)> film() async {
        HdrService.resetForTest();
        PlaybackController.resetForTest();
        final native = FakeNative(t.binding.defaultBinaryMessenger);
        PlayerHost.shared = await PlayerHost.createMedia3();
        final c = PlaybackController(
          request: PlayRequest(
            queue: [QueueItem(key: 'ep1', url: Uri.parse('https://s.example/s/ep1.mkv'), title: 'Tập 1')],
            index: 0,
            start: Duration.zero,
          ),
          onProgress: (_, _, _) {},
          page: PageLink(incoming: const Stream.empty(), send: (_) async {}),
        );
        await c.init();
        await t.pump(const Duration(milliseconds: 10));
        return (native, c);
      }

      const srt = '1\n00:00:01,000 --> 00:00:02,000\nXin chào\n';
      var (native, c) = await film();
      await c.loadLocalSubtitle('a.srt', srt.codeUnits);
      await t.pump();
      await c.subtitleDelay(1.5);
      expect(native.subDelays.last, 1500);
      await c.loadLocalSubtitle('b.srt', srt.codeUnits);
      await t.pump();
      expect(native.subDelays.last, 0);
      await c.loadLocalSubtitle('a.srt', srt.codeUnits);
      await t.pump();
      expect(native.subDelays.last, 1500);
      expect(c.notice.value, contains('+1,5 s như lần trước'));
      await c.dispose();
      await t.pump(const Duration(seconds: 5));
      SubtitleShifts.forget();

      (native, c) = await film();
      await c.loadLocalSubtitle('a.srt', srt.codeUnits);
      await t.pump();
      expect(native.subDelays.last, 1500);
      await c.setSubtitleDelay(0);
      await c.dispose();
      await t.pump(const Duration(seconds: 5));
      expect(await SubtitleShifts.of('ep1', 'device:a.srt'), SubtitleShift.none);
    });
  });
}
