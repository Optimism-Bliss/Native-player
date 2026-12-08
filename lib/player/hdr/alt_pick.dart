/// Picks another version of the same movie / episode that this device can show with correct colours, when the
/// file being played is Dolby Vision without a compatible base layer (profile 5) and no decoder / renderer here can
/// convert it (TV box without a Dolby Vision decoder, gpu-next unavailable). Pure Dart: labels only.
///
/// The server's labels carry the release's video tags ("2160p · HEVC · DV · HDR10 · 18 GB"). Dolby Vision with an
/// HDR10 / HLG tag next to it is almost always profile 7 / 8 (base layer plays everywhere); Dolby Vision alone is the
/// streaming-service profile 5 this is about, so those are skipped.
library;

import '../../bridge.dart';

final _dv = RegExp(r'(^|[^a-z0-9])(dv|dovi|dolby[ ._-]?vision)([^a-z0-9]|$)', caseSensitive: false);
final _hdr = RegExp(r'(^|[^a-z0-9])(hdr(10)?(\+|plus)?|hlg)([^a-z0-9]|$)', caseSensitive: false);
final _uhd = RegExp(r'(^|[^0-9])(2160p?|4k|uhd)([^0-9a-z]|$)', caseSensitive: false);
final _fhd = RegExp(r'(^|[^0-9])1080[pi]?([^0-9]|$)', caseSensitive: false);
final _hd = RegExp(r'(^|[^0-9])720p?([^0-9]|$)', caseSensitive: false);

/// Dolby Vision tag without an HDR10 / HLG tag: likely profile 5 (no compatible base layer).
bool looksDvOnly(String label) => _dv.hasMatch(label) && !_hdr.hasMatch(label);

int _resolution(String label) => _uhd.hasMatch(label)
    ? 3
    : _fhd.hasMatch(label)
    ? 2
    : _hd.hasMatch(label)
    ? 1
    : 0;

/// Best alternative for [currentLabel] (may be empty), or null. Library versions first (direct, already in the
/// library), then cached addon streams; within those the closest resolution to the current one (not above it),
/// HDR10 over SDR when [hdrDisplay] (else SDR first, no tone mapping needed).
AltOption? pickCompatibleAlternative(Alternatives alts, {String currentLabel = '', bool hdrDisplay = false}) {
  final want = _resolution(currentLabel) == 0 ? 3 : _resolution(currentLabel);
  final candidates = [
    ...alts.library,
    ...alts.streams.where((s) => s.cached),
  ].where((o) => !looksDvOnly(o.label) && o.label != currentLabel).toList();
  if (candidates.isEmpty) return null;
  int score(AltOption o) {
    final r = _resolution(o.label);
    var s = o.library ? 1000 : 0;
    s += r == 0 ? 50 : (r <= want ? 100 + r * 10 : 60 - r);
    final hdr = _hdr.hasMatch(o.label);
    s += hdrDisplay == hdr ? 5 : 0;
    return s;
  }

  candidates.sort((a, b) => score(b).compareTo(score(a)));
  return candidates.first;
}
