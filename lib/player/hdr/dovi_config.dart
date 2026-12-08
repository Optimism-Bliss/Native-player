/// Dolby Vision configuration (the `dvcC` / `dvvC` record of MP4 and Matroska, or a `dvhe.PP.LL`
/// codecs string). Layout of the 24-byte record (Dolby Vision streams within the ISO base media
/// file format): version major/minor, then 7 bits profile, 6 bits level, rpu/el/bl present flags,
/// 4 bits `dv_bl_signal_compatibility_id`.
library;

import 'dart:typed_data';

class DoviConfig {
  const DoviConfig({
    required this.profile,
    required this.level,
    this.rpuPresent = true,
    this.elPresent = false,
    this.blPresent = true,
    this.blCompat,
  });

  final int profile;
  final int level;
  final bool rpuPresent;
  final bool elPresent;
  final bool blPresent;

  /// `dv_bl_signal_compatibility_id`: 0 none (profile 5, 10.0), 1 HDR10, 2 SDR, 4 HLG, 6 Blu-ray
  /// UHD HDR10. Null when only a codecs string was available.
  final int? blCompat;

  /// The compatibility id; for profiles whose id is fixed by definition it is implied when the
  /// record is missing (5 → none, 7 → HDR10). Other profiles stay null: P8 can be 8.1, 8.2 or 8.4.
  int? get effectiveBlCompat =>
      blCompat ??
      switch (profile) {
        5 => 0,
        7 => 6,
        _ => null,
      };

  bool get hasEnhancementLayer => elPresent || profile == 7 || profile == 4;
  String get elKind => profile == 7 ? 'FEL/MEL' : 'EL';

  /// "Dolby Vision P8.1", "Dolby Vision P5", "Dolby Vision P7".
  String get label {
    final sub = switch (profile) {
      8 || 10 || 9 => effectiveBlCompat != null ? '.$effectiveBlCompat' : '',
      _ => '',
    };
    return 'Dolby Vision P$profile$sub';
  }

  /// Parses the record (the bytes after the box header). Null when too short or invalid.
  static DoviConfig? fromRecord(List<int> b) {
    if (b.length < 5) return null;
    final major = b[0];
    if (major != 1 && major != 2) return null; // 1.0 (dvcC) or 2.0
    final profile = b[2] >> 1;
    final level = ((b[2] & 1) << 5) | (b[3] >> 3);
    if (profile == 0 || profile > 21 || level == 0) return null;
    return DoviConfig(
      profile: profile,
      level: level,
      rpuPresent: (b[3] >> 2) & 1 == 1,
      elPresent: (b[3] >> 1) & 1 == 1,
      blPresent: b[3] & 1 == 1,
      blCompat: b[4] >> 4,
    );
  }

  /// `dvhe.07.06`, `dvh1.08.04`, `dvav.09.03`, `dav1.10.05`.
  static DoviConfig? fromCodecs(String? codecs) {
    if (codecs == null) return null;
    for (final part in codecs.split(',')) {
      final m = RegExp(r'^\s*(dvhe|dvh1|dvav|dva1|dav1)\.(\d{2})\.(\d{2})\s*$')
          .firstMatch(part);
      if (m == null) continue;
      return DoviConfig(profile: int.parse(m[2]!), level: int.parse(m[3]!));
    }
    return null;
  }

  /// Builds a record (tests, diagnostics).
  Uint8List toRecord() {
    final out = Uint8List(24);
    out[0] = 1;
    out[2] = (profile << 1) | (level >> 5);
    out[3] =
        ((level & 31) << 3) |
        ((rpuPresent ? 1 : 0) << 2) |
        ((elPresent ? 1 : 0) << 1) |
        (blPresent ? 1 : 0);
    out[4] = (blCompat ?? 0) << 4;
    return out;
  }

  Map<String, Object?> toMap() => {
    'profile': profile,
    'level': level,
    'rpu': rpuPresent,
    'el': elPresent,
    'bl': blPresent,
    'blCompat': blCompat,
  };

  @override
  String toString() =>
      '$label level $level${blCompat != null ? ' compat $blCompat' : ''}';
}
