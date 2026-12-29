import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

enum SkipKind { intro, outro }

/// Part of a file that can be skipped.
class SkipSegment {
  const SkipSegment(this.kind, this.start, this.end);
  final SkipKind kind;
  final Duration start;
  final Duration end;

  /// Shown until shortly before the end: a jump of a second or two is not worth a button.
  bool covers(Duration p) => p >= start && p < end - const Duration(seconds: 3);

  @override
  bool operator ==(Object other) => other is SkipSegment && other.kind == kind && other.start == start && other.end == end;
  @override
  int get hashCode => Object.hash(kind, start, end);
  @override
  String toString() => '${kind.name} ${start.inSeconds}-${end.inSeconds}';
}

typedef Chapter = ({String title, Duration start});

// Whole names only: "Introduction" or "Opening Scene" is part of the story.
final _intro = RegExp(r'^(op|opening|intro|opening (credits|theme|song)|intro(-| )?(start|theme)|mở đầu|nhạc mở đầu|片头|片頭|オープニング)( ?\d+)?$', caseSensitive: false);
final _outro = RegExp(r'^(ed|ending|outro|credits|(ending|end|closing) (credits|theme|song)|credits(-| )?start|kết phim|nhạc kết|片尾|エンディング)( ?\d+)?$', caseSensitive: false);

/// Opening and ending found by the names of the file's chapters.
List<SkipSegment> segmentsFromChapters(List<Chapter> chapters, Duration duration) {
  final out = <SkipSegment>[];
  for (final (i, c) in chapters.indexed) {
    final end = i + 1 < chapters.length ? chapters[i + 1].start : duration;
    final length = end - c.start;
    final title = c.title.trim();
    if (length < const Duration(seconds: 15)) continue;
    if (_intro.hasMatch(title) && length <= const Duration(minutes: 4) && c.start < duration * 0.5) {
      out.add(SkipSegment(SkipKind.intro, c.start, end));
    } else if (_outro.hasMatch(title) && c.start > duration * 0.5) {
      out.add(SkipSegment(SkipKind.outro, c.start, end));
    }
  }
  return out;
}

/// Opening / ending marked by hand once for a whole show. The ending is kept as its distance from the end of the
/// file: episodes differ in length, their endings do not.
class SkipMarks {
  const SkipMarks({this.introStart, this.introEnd, this.outroLeft});
  final Duration? introStart;
  final Duration? introEnd;
  final Duration? outroLeft;

  bool get isEmpty => introEnd == null && outroLeft == null;

  static const _prefix = 'skip_marks:';

  static Future<SkipMarks> load(String group) async {
    if (group.isEmpty) return const SkipMarks();
    final raw = (await SharedPreferences.getInstance()).getString('$_prefix$group');
    try {
      final j = jsonDecode(raw ?? '{}');
      Duration? at(String k) => j is Map && j[k] is int ? Duration(seconds: j[k] as int) : null;
      return SkipMarks(introStart: at('is'), introEnd: at('ie'), outroLeft: at('ol'));
    } on FormatException {
      return const SkipMarks();
    }
  }

  Future<void> save(String group) async {
    if (group.isEmpty) return;
    final p = await SharedPreferences.getInstance();
    if (isEmpty && introStart == null) {
      await p.remove('$_prefix$group');
    } else {
      await p.setString('$_prefix$group', jsonEncode({'is': ?introStart?.inSeconds, 'ie': ?introEnd?.inSeconds, 'ol': ?outroLeft?.inSeconds}));
    }
  }

  /// The marks win over the file's chapters: the viewer set them because those were wrong or missing.
  List<SkipSegment> apply(List<SkipSegment> chapters, Duration duration) {
    final end = introEnd, left = outroLeft;
    final hasIntro = end != null && end < duration;
    final hasOutro = left != null && left < duration * 0.5;
    return [
      for (final s in chapters)
        if (!(s.kind == SkipKind.intro ? hasIntro : hasOutro)) s,
      if (hasIntro) SkipSegment(SkipKind.intro, _introFrom(end), end),
      if (hasOutro) SkipSegment(SkipKind.outro, duration - left, duration),
    ];
  }

  Duration _introFrom(Duration end) {
    final start = introStart;
    if (start != null && start < end) return start;
    const usual = Duration(minutes: 3);
    return end <= usual ? Duration.zero : end - usual;
  }
}
