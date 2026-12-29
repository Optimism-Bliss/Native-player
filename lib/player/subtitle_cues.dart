/// Subtitle files read as text and time, for players other than mpv: DLNA TVs get SRT ([toSrt]), Android TV draws the
/// lines itself ([readSubtitle]). Of ASS / SSA only text and time stay, its styling and positions are dropped.
library;

/// One subtitle, on screen from [start] to [end]. The text may carry `<i>`, `<b>`, `<font>`.
class SubtitleCue {
  const SubtitleCue(this.start, this.end, this.text, {this.top = false});
  final Duration start, end;
  final String text;

  /// At the top of the picture: `{\an8}` in SRT, for signs or a second speaker.
  final bool top;
}

bool _isAss(String s) => s.trimLeft().startsWith('[Script Info]') || RegExp(r'^\s*Dialogue:', multiLine: true).hasMatch(s);

/// The lines of an SRT, WebVTT, ASS or SSA file in the order they appear; empty when it is none of these.
List<SubtitleCue> readSubtitle(String s) {
  final cues = [for (final c in _isAss(s) ? _assCues(s) : _blockCues(s, keepTags: true)) _plain(c)];
  return cues.where((c) => c.text.isNotEmpty && c.end > c.start).toList()..sort((a, b) => a.start.compareTo(b.start));
}

final _override = RegExp(r'\{\\[^}]*\}');

SubtitleCue _plain(SubtitleCue c) => SubtitleCue(
  c.start,
  c.end,
  c.text.replaceAll(_override, '').trim(),
  top: RegExp(r'\{\\an[789]\}').hasMatch(c.text),
);

String _srtTime(Duration d) {
  String p(int n, [int w = 2]) => n.toString().padLeft(w, '0');
  return '${p(d.inHours)}:${p(d.inMinutes % 60)}:${p(d.inSeconds % 60)},${p(d.inMilliseconds % 1000, 3)}';
}

Duration? _blockTime(String s) {
  final m = RegExp(r'^(?:(\d+):)?(\d{1,2}):(\d{2})[.,](\d{1,3})$').firstMatch(s.trim());
  if (m == null) return null;
  return Duration(
    hours: int.tryParse(m[1] ?? '0') ?? 0,
    minutes: int.parse(m[2]!),
    seconds: int.parse(m[3]!),
    milliseconds: int.parse(m[4]!.padRight(3, '0')),
  );
}

Duration? _assTime(String s) {
  final m = RegExp(r'^(\d+):(\d{2}):(\d{2})[.](\d{1,2})$').firstMatch(s.trim());
  if (m == null) return null;
  return Duration(hours: int.parse(m[1]!), minutes: int.parse(m[2]!), seconds: int.parse(m[3]!), milliseconds: int.parse(m[4]!.padRight(2, '0')) * 10);
}

String _write(List<SubtitleCue> cues) {
  cues.sort((a, b) => a.start.compareTo(b.start));
  final b = StringBuffer();
  var n = 0;
  for (final c in cues) {
    if (c.text.trim().isEmpty) continue;
    b.write('${++n}\r\n${_srtTime(c.start)} --> ${_srtTime(c.end)}\r\n${c.text.trim()}\r\n\r\n');
  }
  return b.toString();
}

/// SRT and WebVTT: blocks with a line "start --> end" followed by the text.
List<SubtitleCue> _blockCues(String s, {bool keepTags = false}) {
  final cues = <SubtitleCue>[];
  final tags = RegExp(keepTags ? r'</?(c|v|ruby|rt|lang)\b[^>]*>|<[\d:.]+>' : r'</?(c|v|i|b|u|ruby|rt|lang)[^>]*>');
  for (final block in s.replaceAll('\r\n', '\n').replaceAll('\r', '\n').split(RegExp(r'\n\s*\n'))) {
    final lines = block.split('\n');
    final i = lines.indexWhere((l) => l.contains('-->'));
    if (i < 0) continue;
    final parts = lines[i].split('-->');
    final a = _blockTime(parts[0]), b = _blockTime(parts[1].trim().split(RegExp(r'\s+')).first);
    if (a == null || b == null) continue;
    cues.add(SubtitleCue(a, b, lines.skip(i + 1).join('\n').replaceAll(tags, '')));
  }
  return cues;
}

List<SubtitleCue> _assCues(String s) {
  final cues = <SubtitleCue>[];
  var fields = <String>[];
  for (final raw in s.replaceAll('\r\n', '\n').split('\n')) {
    final line = raw.trim();
    if (line.toLowerCase().startsWith('format:') && fields.isEmpty) {
      fields = line.substring(7).split(',').map((f) => f.trim().toLowerCase()).toList();
      if (!fields.contains('text')) fields = [];
      continue;
    }
    if (!line.toLowerCase().startsWith('dialogue:')) continue;
    final f = fields.isEmpty ? ['layer', 'start', 'end', 'style', 'name', 'marginl', 'marginr', 'marginv', 'effect', 'text'] : fields;
    final parts = line.substring(9).split(',');
    if (parts.length < f.length) continue;
    final textAt = f.indexOf('text');
    final text = parts.sublist(textAt).join(',');
    final a = _assTime(parts[f.indexOf('start')]), b = _assTime(parts[f.indexOf('end')]);
    if (a == null || b == null) continue;
    // drawing commands ({\p1}…) are shapes, not text
    if (RegExp(r'\{[^}]*\\p[1-9]').hasMatch(text)) continue;
    final clean = text.replaceAll(RegExp(r'\{[^}]*\}'), '').replaceAll(RegExp(r'\\[Nn]'), '\n').replaceAll(r'\h', ' ');
    cues.add(SubtitleCue(a, b, clean));
  }
  return cues;
}

/// Any subtitle text -> SRT (already SRT: unchanged).
String toSrt(String s) {
  final t = s.startsWith('﻿') ? s.substring(1) : s;
  if (t.trimLeft().startsWith('WEBVTT')) return _write(_blockCues(t));
  return _isAss(t) ? _write(_assCues(t)) : t;
}
