import 'subtitle_cues.dart';

/// What [readLinesAround] needs of mpv.
abstract interface class SubtitleProbe {
  Future<List<String>> props(List<String> names);
  Future<void> setProps(Map<String, String> values);
  Future<void> command(List<String> cmd);
}

/// Codecs that are pictures: no text to read.
bool isPictureSubtitle(String? codec) => const {
  'hdmv_pgs_subtitle',
  'dvd_subtitle',
  'dvb_subtitle',
  'dvb_teletext',
  'xsub',
}.contains(codec);

/// The lines of a subtitle inside the film near the place it is stopped at, in order. mpv has those it played and those
/// downloaded ahead; it is stepped from line to line, hidden, and put back as it was. Nothing is downloaded for it.
Future<List<SubtitleCue>> readLinesAround(SubtitleProbe mpv, {int most = 60, double within = 120}) async {
  final [delayWas, speedText, visible, posText] = await mpv.props(['sub-delay', 'sub-speed', 'sub-visibility', 'time-pos']);
  final pos = double.tryParse(posText), speed = double.tryParse(speedText) ?? 1, delay0 = double.tryParse(delayWas) ?? 0;
  if (pos == null || speed <= 0) return const [];
  final found = <int, SubtitleCue>{};
  Duration sec(double s) => Duration(milliseconds: (s * 1000).round());

  /// The line on screen with the delay in use; false once there is no further one.
  double? last;
  Future<bool> take({bool stepped = true}) async {
    final [d, text, start, end] = await mpv.props(['sub-delay', 'sub-text', 'sub-start', 'sub-end']);
    final delay = double.tryParse(d);
    if (delay == null || (stepped && delay == last) || (delay - delay0).abs() > within) return false;
    last = delay;
    // a step stops 10 ms into the line: with two at once, sub-start is that of the earlier one
    final from = stepped ? (pos - delay) / speed - 0.01 : double.tryParse(start), to = double.tryParse(end);
    if (text.trim().isNotEmpty && from != null && to != null && to > from && from >= 0) {
      found.putIfAbsent((from * 20).round(), () => SubtitleCue(sec(from), sec(to), text));
    }
    return true;
  }

  try {
    await mpv.setProps({'sub-visibility': 'no'});
    for (final way in ['-1', '1']) {
      await mpv.setProps({'sub-delay': delayWas});
      last = delay0;
      for (var i = 0; i < most; i++) {
        await mpv.command(['sub-step', way]);
        if (!await take()) break;
      }
    }
    // the one on screen now: no step leads to it
    await mpv.setProps({'sub-delay': delayWas});
    await take(stepped: false);
  } finally {
    await mpv.setProps({'sub-delay': delayWas, 'sub-visibility': visible == 'no' ? 'no' : 'yes'});
  }
  final cues = found.values.toList()..sort((a, b) => a.start.compareTo(b.start));
  return [
    for (final (i, c) in cues.indexed)
      // still on screen from before: not said again
      if (i > 0 && cues[i - 1].end > c.start && c.text.startsWith('${cues[i - 1].text}\n'))
        SubtitleCue(c.start, c.end, c.text.substring(cues[i - 1].text.length + 1))
      else
        c,
  ];
}
