import 'package:flutter_test/flutter_test.dart';
import 'package:torbox_strm_player/bridge.dart';
import 'package:torbox_strm_player/player/subtitle_tools.dart';

const key = 'abcdefgh1234';
const sub = ServerSubtitle(id: 'aio:x', label: 'English', language: 'en');
const other = ServerSubtitle(id: 'aio:y', label: 'Khác');

SubtitleTranslation answer(int req, {int done = 0, int total = 10, String error = '', String? srt, bool running = true}) =>
    SubtitleTranslation.parse({
      'key': key, 'id': 'aio:x', 'req': req, 'total': total, 'done': done, 'running': running, 'error': error, 'srt': srt, //
    });

SubtitleSync timing(int req, String state, {double scale = 1, int offset = 0}) =>
    SubtitleSync.parse({'key': key, 'id': 'aio:x', 'req': req, 'state': state, 'scale': scale, 'offset_ms': offset, 'error': 'hỏng'});

void main() {
  final asked = <Map<String, Object?>>[];
  final said = <String>[];
  Future<bool> ask(String type, ServerSubtitle s, Map<String, Object?> r) async {
    asked.add({'type': type, 'id': s.id, ...r});
    return true;
  }

  setUp(() {
    asked.clear();
    said.clear();
  });

  group('translation', () {
    final shown = <String>[];
    SubtitleTranslator make({AskAboutSubtitle? asker}) => SubtitleTranslator(
      ask: asker ?? ask,
      position: () => const Duration(seconds: 90),
      show: (s, srt) async => shown.add('${s.id} $srt'),
      say: said.add,
    )..target.value = 'vi';
    setUp(shown.clear);

    testWidgets('polls from the position on screen until everything is translated', (t) async {
      final tr = make();
      await tr.start(sub);
      expect(asked.single, {'type': 'subTr', 'id': 'aio:x', 'at_ms': 90000, 'have': null, 'req': 1, 'label': 'English'});
      await tr.onAnswer(answer(1));
      await t.pump(const Duration(seconds: 2));
      expect(asked.last['req'], 2);
      await tr.onAnswer(answer(2, done: 4, srt: 'bốn câu'));
      expect(shown, ['aio:x bốn câu']);
      await tr.onAnswer(answer(1, done: 1, srt: 'trả lời cũ'));
      expect(shown, hasLength(1));
      await t.pump(const Duration(seconds: 4));
      expect(asked.last['have'], 4);
      await tr.onAnswer(SubtitleTranslation.parse({'key': key, 'req': 3, 'total': 10, 'done': 10, 'saved': 'up:7', 'srt': 'hết'}));
      expect(tr.state.value!.saved, isTrue);
      expect(tr.state.value!.running, isFalse);
      await t.pump(const Duration(seconds: 30));
      expect(asked, hasLength(3));
      tr.dispose();
    });

    testWidgets('an error waits for a manual retry, stop forgets the source', (t) async {
      final tr = make();
      await tr.start(sub);
      await tr.onAnswer(answer(1, error: 'hết lượt', running: false));
      expect(tr.state.value!.error, 'hết lượt');
      await t.pump(const Duration(seconds: 30));
      expect(asked, hasLength(1));
      await tr.retry();
      expect(asked.last['retry'], isTrue);
      tr.stop();
      await tr.onAnswer(answer(2, done: 5, srt: 'muộn'));
      expect(shown, isEmpty);
      expect(tr.state.value, isNull);
      tr.dispose();
    });

    testWidgets('nothing is left running when there is no page to ask', (t) async {
      final tr = make(asker: (_, _, _) async => false);
      await tr.start(sub);
      expect(tr.state.value, isNull);
      expect(tr.source, isNull);
      expect(said, isEmpty);
      tr.dispose();
    });
  });

  group('timing', () {
    final corrections = <(double, Duration)>[];
    SubtitleTiming make() => SubtitleTiming(ask: ask, correct: (s, o) async => corrections.add((s, o)), say: said.add);
    setUp(corrections.clear);

    testWidgets('corrects once found and undoes it for another subtitle', (t) async {
      final tm = make();
      await tm.start(sub, audio: true);
      await tm.onAnswer(timing(1, 'running'));
      await t.pump(const Duration(seconds: 3));
      expect(asked.last, {'type': 'subSync', 'id': 'aio:x', 'audio': true, 'req': 2});
      await tm.onAnswer(timing(2, 'done', scale: 1.001, offset: -1500));
      expect(corrections, [(1.001, const Duration(milliseconds: -1500))]);
      expect(said.single, startsWith('Đã khớp phụ đề: −1.5 s'));
      await tm.switchedTo('aio:x');
      expect(corrections, hasLength(1));
      await tm.switchedTo('aio:y');
      expect(corrections.last, (1.0, Duration.zero));
      expect(tm.state.value, isNull);
      tm.dispose();
    });

    testWidgets('a result that arrives after the subtitle was changed is not applied to the new one', (t) async {
      final tm = make();
      await tm.start(sub);
      await tm.switchedTo(other.id);
      await tm.onAnswer(timing(1, 'done', offset: 2000));
      expect(corrections, isEmpty);
      await t.pump(const Duration(seconds: 10));
      expect(asked, hasLength(1));
      tm.dispose();
    });

    testWidgets('an error is shown and not retried by itself', (t) async {
      final tm = make();
      await tm.start(sub);
      await tm.onAnswer(timing(1, 'error'));
      expect(tm.state.value!.state, 'error');
      expect(said.single, 'Không tự khớp được: hỏng');
      await t.pump(const Duration(seconds: 10));
      expect(asked, hasLength(1));
      tm.dispose();
    });
  });
}
