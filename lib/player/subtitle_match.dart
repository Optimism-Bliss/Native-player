/// "Khớp theo câu đang nghe": the viewer marks the moment a line is spoken, then picks that line of the subtitle; the
/// difference is how far the subtitle is off.
library;

import 'subtitle_cues.dart';

final _tags = RegExp(r'</?[a-zA-Z][^>]*>');
final _spaces = RegExp(r'\s+');

/// The lines of a subtitle file to pick from: plain text on one line each, in order. A line cut into several with the
/// same text (ASS effects) counts once.
List<SubtitleCue> linesToPick(String subtitle) => tidyLines(readSubtitle(subtitle));

List<SubtitleCue> tidyLines(List<SubtitleCue> cues) {
  final out = <SubtitleCue>[];
  for (final c in cues) {
    final text = c.text.replaceAll(_tags, '').replaceAll(_spaces, ' ').trim();
    if (text.isEmpty) continue;
    final last = out.lastOrNull;
    if (last != null && last.text == text && c.start - last.end < const Duration(milliseconds: 200)) {
      out.last = SubtitleCue(last.start, c.end > last.end ? c.end : last.end, text);
    } else {
      out.add(SubtitleCue(c.start, c.end, text));
    }
  }
  return out;
}

class SubtitleMatch {
  const SubtitleMatch({required this.lines, required this.heardAt, this.scale = 1, this.delay = Duration.zero});

  final List<SubtitleCue> lines;

  /// Position in the film where the line starts to be spoken.
  final Duration heardAt;

  /// Timing in use now: time t of the file is shown at [scale]·t + [delay].
  final double scale;
  final Duration delay;

  /// What a finger lags behind the ear.
  static const reaction = Duration(milliseconds: 200);

  /// The line whose start is nearest to [heardAt] with the timing in use now.
  int get nearest {
    var best = 0;
    for (var i = 1; i < lines.length; i++) {
      if (changeFor(lines[i]).abs() < changeFor(lines[best]).abs()) best = i;
    }
    return best;
  }

  /// Delay that shows [line] right when it is spoken.
  Duration delayFor(SubtitleCue line) => heardAt - line.start * scale;

  /// By how much that moves the subtitle from where it is now.
  Duration changeFor(SubtitleCue line) => delayFor(line) - delay;
}

/// "+2,4 s", "−0,3 s".
String formatShift(Duration d) {
  final tenths = (d.inMilliseconds.abs() / 100).round();
  return '${d.isNegative && tenths > 0 ? '−' : '+'}${tenths ~/ 10},${tenths % 10} s';
}
