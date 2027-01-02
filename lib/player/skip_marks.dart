import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

enum SkipKind { recap, intro, outro }

/// Part of a file that can be skipped.
class SkipSegment {
  const SkipSegment(this.kind, this.start, this.end, {this.sure = true});
  final SkipKind kind;
  final Duration start;
  final Duration end;

  /// false = made for another cut of this episode, maybe: a button is fine, a jump without asking is not.
  final bool sure;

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

/// Parts other viewers marked for this episode (server: TheIntroDB), in seconds. Files of one episode differ: an
/// ending that falls where endings are, and leaves time for one, shows that the times fit this file.
List<SkipSegment> segmentsFromServer(Object? raw, Duration duration) {
  if (raw is! List || duration <= Duration.zero) return const [];
  Duration at(num s) => Duration(milliseconds: (s * 1000).round());
  final parts = [
    for (final x in raw)
      if (x is Map && x['start'] is num && (x['end'] is num || x['end'] == null))
        if (SkipKind.values.asNameMap()[x['kind']] case final kind?) (kind: kind, start: at(x['start'] as num), end: x['end'] == null ? duration : at(x['end'] as num)),
  ];
  // up to 6 minutes, in a short episode no more than a quarter of it
  const usual = Duration(minutes: 6);
  final longest = [duration * 0.15, duration * 0.25 < usual ? duration * 0.25 : usual].reduce((a, b) => a > b ? a : b);
  final sure = parts.any((p) {
    final left = duration - p.start;
    return p.kind == SkipKind.outro && left >= const Duration(seconds: 40) && left <= longest && p.end <= duration + const Duration(seconds: 5);
  });
  return [
    for (final p in parts)
      if (p.start < p.end)
        if (p.kind == SkipKind.outro ? duration - p.start >= const Duration(seconds: 10) && duration - p.start <= longest : p.end < duration * 0.5)
          SkipSegment(p.kind, p.start, p.end < duration ? p.end : duration, sure: sure),
  ];
}

/// Opening / ending marked by hand once for a whole show. The ending is kept as its distance from the end of the
/// file: episodes differ in length, their endings do not.
class SkipMarks {
  const SkipMarks({this.introStart, this.introEnd, this.outroLeft, this.unsent = false});
  final Duration? introStart;
  final Duration? introEnd;
  final Duration? outroLeft;

  /// Set on this device while the server could not be told.
  final bool unsent;

  /// {"is","ie","ol"} in seconds, here and on the server.
  static SkipMarks fromJson(Object? j) {
    Duration? at(String k) => j is Map && j[k] is int ? Duration(seconds: j[k] as int) : null;
    return SkipMarks(introStart: at('is'), introEnd: at('ie'), outroLeft: at('ol'), unsent: j is Map && j['u'] == 1);
  }

  Map<String, int> toJson() => {'is': ?introStart?.inSeconds, 'ie': ?introEnd?.inSeconds, 'ol': ?outroLeft?.inSeconds};

  bool get isEmpty => introEnd == null && outroLeft == null;

  static const _prefix = 'skip_marks:';

  static Future<SkipMarks> load(String group) async {
    if (group.isEmpty) return const SkipMarks();
    final raw = (await SharedPreferences.getInstance()).getString('$_prefix$group');
    try {
      return fromJson(jsonDecode(raw ?? '{}'));
    } on FormatException {
      return const SkipMarks();
    }
  }

  Future<void> save(String group, {bool unsent = false}) async {
    if (group.isEmpty) return;
    final p = await SharedPreferences.getInstance();
    if (isEmpty && introStart == null && !unsent) {
      await p.remove('$_prefix$group');
    } else {
      await p.setString('$_prefix$group', jsonEncode({...toJson(), if (unsent) 'u': 1}));
    }
  }

  /// The marks win over what was [found] (chapters, server): the viewer set them because that was wrong or missing.
  List<SkipSegment> apply(List<SkipSegment> found, Duration duration) {
    final end = introEnd, left = outroLeft;
    final hasIntro = end != null && end < duration;
    final hasOutro = left != null && left < duration * 0.5;
    return [
      for (final s in found)
        if (!switch (s.kind) {
          SkipKind.intro => hasIntro,
          SkipKind.outro => hasOutro,
          // one that runs into the marked opening would skip past its end
          SkipKind.recap => hasIntro && s.start < end && s.end > _introFrom(end),
        })
          s,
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
