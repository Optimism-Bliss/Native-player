/// Subtitles for TVs: DLNA renderers read SRT (Samsung, LG, Sony…). WebVTT and ASS / SSA are converted; ASS styling
/// and positioning are dropped (TVs cannot render them), the text and timing stay.
library;

String _srtTime(Duration d) {
  String p(int n, [int w = 2]) => n.toString().padLeft(w, '0');
  return '${p(d.inHours)}:${p(d.inMinutes % 60)}:${p(d.inSeconds % 60)},${p(d.inMilliseconds % 1000, 3)}';
}

Duration? _vttTime(String s) {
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

class _Cue {
  _Cue(this.start, this.end, this.text);
  final Duration start, end;
  final String text;
}

String _write(List<_Cue> cues) {
  cues.sort((a, b) => a.start.compareTo(b.start));
  final b = StringBuffer();
  var n = 0;
  for (final c in cues) {
    if (c.text.trim().isEmpty) continue;
    b.write('${++n}\r\n${_srtTime(c.start)} --> ${_srtTime(c.end)}\r\n${c.text.trim()}\r\n\r\n');
  }
  return b.toString();
}

String _vttToSrt(String s) {
  final cues = <_Cue>[];
  for (final block in s.replaceAll('\r\n', '\n').split(RegExp(r'\n\s*\n'))) {
    final lines = block.split('\n');
    final i = lines.indexWhere((l) => l.contains('-->'));
    if (i < 0) continue;
    final parts = lines[i].split('-->');
    final a = _vttTime(parts[0]), b = _vttTime(parts[1].trim().split(RegExp(r'\s+')).first);
    if (a == null || b == null) continue;
    final text = lines.skip(i + 1).join('\n').replaceAll(RegExp(r'</?(c|v|i|b|u|ruby|rt|lang)[^>]*>'), '');
    cues.add(_Cue(a, b, text));
  }
  return _write(cues);
}

String _assToSrt(String s) {
  final cues = <_Cue>[];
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
    cues.add(_Cue(a, b, clean));
  }
  return _write(cues);
}

/// Any subtitle text -> SRT (already SRT: unchanged).
String toSrt(String s) {
  final t = s.startsWith('﻿') ? s.substring(1) : s;
  final head = t.trimLeft();
  if (head.startsWith('WEBVTT')) return _vttToSrt(t);
  if (head.startsWith('[Script Info]') || RegExp(r'^\s*Dialogue:', multiLine: true).hasMatch(t)) return _assToSrt(t);
  return t;
}
