/// Which version of a film a DLNA TV is most likely to play, from the version labels (file names: "2160p",
/// "x265", "DV", "HDR10", "10bit"…). TVs decode in hardware and many (Full HD sets, models before ~2017) cannot play
/// 4K, HEVC 10-bit, HDR or Dolby Vision; H.264 1080p plays almost everywhere.
library;

import '../../bridge.dart';

final _w = RegExp(r'[^a-z0-9]+');

Set<String> _tokens(String label) => label.toLowerCase().split(_w).where((t) => t.isNotEmpty).toSet();

/// Higher = more likely to play on any TV. Never negative for a plain H.264 1080p / 720p file.
int tvScore(String label) {
  final t = _tokens(label);
  final l = label.toLowerCase();
  var s = 0;
  if (t.contains('2160p') || t.contains('4k') || t.contains('uhd')) s -= 40;
  if (t.contains('1080p') || t.contains('1080i')) s += 20;
  if (t.contains('720p')) s += 15;
  if (t.contains('x264') || t.contains('h264') || t.contains('avc') || l.contains('h.264')) s += 25;
  if (t.contains('x265') || t.contains('h265') || t.contains('hevc') || l.contains('h.265')) s -= 10;
  if (t.contains('10bit') || l.contains('10-bit') || t.contains('hi10p')) s -= 15;
  if (t.contains('dv') || t.contains('dovi') || l.contains('dolby vision')) s -= 30;
  if (t.contains('hdr') || t.contains('hdr10') || t.contains('hdr10plus')) s -= 15;
  if (t.contains('av1')) s -= 30;
  if (t.contains('remux')) s -= 10; // very high bitrate
  if (t.contains('mp4')) s += 5;
  return s;
}

/// Library versions and cached addon streams, most TV-friendly first, without the one that just failed.
List<AltOption> rankForTv(Alternatives alts, {String? failedLabel}) {
  final all = [...alts.library, ...alts.streams.where((s) => s.cached)].where((o) => o.label != failedLabel).toList();
  all.sort((a, b) {
    final d = tvScore(b.label) - tvScore(a.label);
    if (d != 0) return d;
    return (b.library ? 1 : 0) - (a.library ? 1 : 0);
  });
  return all;
}
