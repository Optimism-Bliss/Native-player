import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:torbox_strm_player/player/skip_marks.dart';

Duration s(int v) => Duration(seconds: v);
SkipSegment intro(int a, int b) => SkipSegment(SkipKind.intro, s(a), s(b));
SkipSegment outro(int a, int b) => SkipSegment(SkipKind.outro, s(a), s(b));

void main() {
  final total = s(1440);

  test('opening and ending from chapter names', () {
    List<SkipSegment> of(List<(String, int)> c) => segmentsFromChapters([for (final (t, at) in c) (title: t, start: s(at))], total);
    expect(of([('Prologue', 0), ('OP', 60), ('Part A', 150), ('ED', 1300), ('Preview', 1390)]), [intro(60, 150), outro(1300, 1390)]);
    expect(of([('Intro', 0), ('Episode', 90), ('End Credits', 1350)]), [intro(0, 90), outro(1350, 1440)]);
    expect(of([('片头', 0), ('正片', 100), ('片尾', 1300)]), [intro(0, 100), outro(1300, 1440)]);
    // story, not titles
    expect(of([('Introduction', 0), ('Opening Scene', 100), ('Operation', 200), ('The Ending', 1300)]), isEmpty);
    expect(of([('Chapter 1', 0), ('Chapter 2', 700)]), isEmpty);
    // too long / too short / in the wrong half
    expect(of([('Opening', 0), ('Rest', 900)]), isEmpty);
    expect(of([('OP', 0), ('Rest', 5)]), isEmpty);
    expect(of([('Credits', 0), ('Rest', 60)]), isEmpty);
  });

  test('marks: the ending follows the length of the episode, marks win over chapters', () {
    final m = SkipMarks(introEnd: s(95), outroLeft: s(100));
    expect(m.apply(const [], total), [intro(0, 95), outro(1340, 1440)]);
    expect(m.apply([intro(10, 50)], s(1200)), [intro(0, 95), outro(1100, 1200)]);
    expect(SkipMarks(introEnd: s(95)).apply([intro(1, 9), outro(1300, 1440)], total), [outro(1300, 1440), intro(0, 95)]);
    expect(SkipMarks(introStart: s(200), introEnd: s(290)).apply(const [], total), [intro(200, 290)]);
    // only the end is known and it is late: not the whole cold open
    expect(SkipMarks(introEnd: s(400)).apply(const [], total), [intro(220, 400)]);
    // a very short episode of the same show
    expect(m.apply(const [], s(90)), isEmpty);
  });

  test('shown until shortly before the end', () {
    expect([intro(10, 90).covers(s(9)), intro(10, 90).covers(s(10)), intro(10, 90).covers(s(86)), intro(10, 90).covers(s(88))], [false, true, true, false]);
  });

  test('kept per show', () async {
    SharedPreferences.setMockInitialValues({'skip_marks:hong': 'x{'});
    await SkipMarks(introStart: s(5), introEnd: s(95), outroLeft: s(80)).save('bo-a');
    final back = await SkipMarks.load('bo-a');
    expect((back.introStart, back.introEnd, back.outroLeft), (s(5), s(95), s(80)));
    expect((await SkipMarks.load('bo-b')).isEmpty, true);
    expect((await SkipMarks.load('hong')).isEmpty, true);
    await const SkipMarks().save('bo-a');
    expect((await SkipMarks.load('bo-a')).introStart, isNull);
  });

  group('times from the server', () {
    const d = Duration(minutes: 20);
    List<SkipSegment> of(List<Object?> raw) => segmentsFromServer(raw, d);
    Map<String, Object?> part(String kind, num start, num? end) => {'kind': kind, 'start': start, 'end': end};

    test('an ending where endings are: the times fit this file', () {
      final s = of([part('recap', 0, 30.5), part('intro', 0, 127), part('outro', 1068, null)]);
      expect(s.map((x) => '$x'), ['recap 0-30', 'intro 0-127', 'outro 1068-1200']);
      expect(s.every((x) => x.sure), isTrue);
    });

    test('made for another cut, or no ending to check with: a button, no jump', () {
      expect(of([part('intro', 0, 90), part('outro', 300, null)]).map((x) => '$x ${x.sure}'), ['intro 0-90 false']);
      expect(of([part('intro', 0, 90), part('outro', 1400, null)]).map((x) => '$x ${x.sure}'), ['intro 0-90 false']);
      expect(of([part('intro', 0, 90)]).single.sure, isFalse);
    });

    test('not sure either: too little left for an ending, one that goes on past this file, the middle of a short one', () {
      List<String> at(int seconds, num from, num? to) => [
        for (final x in segmentsFromServer([part('intro', 0, 60), part('outro', from, to)], s(seconds))) '$x ${x.sure}',
      ];
      // 24:00 with the ending at 22:00, this file has two minutes less
      expect(at(1350, 1320, null), ['intro 0-60 false', 'outro 1320-1350 false']);
      expect(at(1400, 1320, 1440), ['intro 0-60 false', 'outro 1320-1400 false']);
      expect(at(1440, 1320, 1440), ['intro 0-60 true', 'outro 1320-1440 true']);
      // 7 minutes: an ending may take a quarter of it
      expect(at(420, 200, null), ['intro 0-60 false']);
      expect(at(420, 360, null), ['intro 0-60 true', 'outro 360-420 true']);
      // an hour: 15 %
      expect(at(3600, 3600 - 500, null), ['intro 0-60 true', 'outro 3100-3600 true']);
      expect(at(3600, 3600 - 600, null), ['intro 0-60 false']);
    });

    test('nonsense is dropped', () {
      expect(of([part('intro', 900, 990), part('intro', 9, 5), part('preview', 0, 9), {'kind': 'intro'}, 'x', null]), isEmpty);
      expect(segmentsFromServer(null, d), isEmpty);
      expect(segmentsFromServer([part('intro', 0, 90)], Duration.zero), isEmpty);
    });

    test('marks set by hand win, part by part', () {
      const marks = SkipMarks(introEnd: Duration(seconds: 60));
      expect(marks.apply(of([part('intro', 0, 127), part('outro', 1068, null)]), d).map((x) => '$x'), ['outro 1068-1200', 'intro 0-60']);
      // a recap that runs over the marked opening goes too, one before it stays
      expect(marks.apply(of([part('recap', 0, 120)]), d).map((x) => '$x'), ['intro 0-60']);
      const later = SkipMarks(introStart: Duration(seconds: 50), introEnd: Duration(seconds: 140));
      expect(later.apply(of([part('recap', 0, 45)]), d).map((x) => '$x'), ['recap 0-45', 'intro 50-140']);
    });
  });
}
