import 'package:shared_preferences/shared_preferences.dart';

import '../api/models.dart';

/// Hồ sơ chất lượng trên từng thiết bị (tương đương `QPN` trong `src/ui-core.js`).
enum QualityProfile {
  auto('Tự động (theo màn hình)'),
  tv4k('TV 4K / máy mạnh'),
  weak('Box / TV yếu (<= 1080p, H.264)'),
  data('Tiết kiệm dữ liệu (<= 720p, nhẹ)'),
  vsub('Ưu tiên có phụ đề Việt');

  const QualityProfile(this.label);
  final String label;

  static QualityProfile fromKey(String? key) =>
      values.where((v) => v.name == key).firstOrNull ?? QualityProfile.auto;
}

class QualityProfileStore {
  static const _prefKey = 'native_qprof_v1';

  static Future<QualityProfile> load() async {
    final prefs = await SharedPreferences.getInstance();
    return QualityProfile.fromKey(prefs.getString(_prefKey));
  }

  static Future<void> save(QualityProfile profile) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefKey, profile.name);
  }
}

/// Thông số kỹ thuật suy ra từ tên file (giống `tech()` trong `src/ui-core.js`).
class FileTech {
  const FileTech({
    this.codec = '',
    this.hdr = 'sdr',
    this.source = '',
    this.edition = '',
  });

  final String codec;
  final String hdr;
  final String source;
  final String edition;

  static final _reAv1 = RegExp(r'[^a-z]av1[^a-z]');
  static final _reHevc = RegExp(r'x265|h\.?265|hevc');
  static final _reH264 = RegExp(r'x264|h\.?264|avc');
  static final _reDv = RegExp(r'dovi|dolby.?vision|[^a-z]dv[^a-z]');
  static final _reHdr = RegExp(r'hdr');
  static final _reBluray = RegExp(r'blu-?ray|bdrip|brrip');
  static final _reWebdl = RegExp(r'web[-.]?dl');
  static final _reWebrip = RegExp(r'web-?rip');

  static FileTech parse(String? fileName) {
    final n = ' ${(fileName ?? '').toLowerCase()} ';
    final codec = _reAv1.hasMatch(n)
        ? 'av1'
        : _reHevc.hasMatch(n)
        ? 'hevc'
        : _reH264.hasMatch(n)
        ? 'h264'
        : '';
    final hdr = _reDv.hasMatch(n)
        ? 'dv'
        : _reHdr.hasMatch(n)
        ? 'hdr'
        : 'sdr';
    final source = n.contains('remux')
        ? 'remux'
        : _reBluray.hasMatch(n)
        ? 'bluray'
        : _reWebdl.hasMatch(n)
        ? 'webdl'
        : _reWebrip.hasMatch(n)
        ? 'webrip'
        : n.contains('hdtv')
        ? 'hdtv'
        : n.contains('dvd')
        ? 'dvd'
        : '';
    final edition = RegExp(r"director'?s?[ ._-]?cut").hasMatch(n)
        ? 'dc'
        : n.contains('extended')
        ? 'ext'
        : RegExp(r'ultimate[ ._-]?(cut|edition)').hasMatch(n)
        ? 'ult'
        : RegExp(r'final[ ._-]?cut').hasMatch(n)
        ? 'final'
        : (n.contains('unrated') || n.contains('uncut'))
        ? 'uncut'
        : n.contains('theatrical')
        ? 'theat'
        : RegExp(r'[^a-z]imax[^a-z]').hasMatch(n)
        ? 'imax'
        : n.contains('criterion')
        ? 'crit'
        : n.contains('remaster')
        ? 'rem'
        : RegExp(r'special[ ._-]?edition').hasMatch(n)
        ? 'se'
        : '';
    return FileTech(codec: codec, hdr: hdr, source: source, edition: edition);
  }
}

class DeviceDecodeCaps {
  const DeviceDecodeCaps({
    this.hevc = true,
    this.av1 = true,
    this.hdr = true,
    this.dv = true,
  });

  final bool hevc;
  final bool av1;
  final bool hdr;
  final bool dv;
}

class ScoredVersion {
  const ScoredVersion({required this.index, required this.score, required this.reasons});

  final int index;
  final double score;
  final List<String> reasons;
}

/// Bộ chấm điểm chọn bản phát tối ưu cho thiết bị native (port từ `verScore` / `bestVer`).
class VersionScorer {
  static const _resRanks = {'2160p': 4, '1440p': 3, '1080p': 2, '720p': 1};
  static const _hdrLabels = {'hdr': 'HDR', 'hdr10': 'HDR10', 'dv': 'Dolby Vision', 'hlg': 'HLG'};
  static const _sourceLabels = {
    'remux': 'Remux',
    'bluray': 'BluRay',
    'webdl': 'WEB-DL',
    'webrip': 'WEBRip',
    'hdtv': 'HDTV',
    'dvd': 'DVD',
  };
  static const _codecLabels = {'hevc': 'HEVC', 'av1': 'AV1', 'h264': 'H.264'};
  static final _reVietSub = RegExp(r'viet|vie\b|vietsub|thuyet ?minh|\bvi\b', caseSensitive: false);

  static int resRank(String? res) => _resRanks[res] ?? 0;

  static int screenRank(int? shortSidePx) {
    final p = shortSidePx ?? 0;
    if (p <= 0) return 4;
    if (p <= 800) return 1;
    if (p <= 1200) return 2;
    if (p <= 1600) return 3;
    return 4;
  }

  static ScoredVersion score(
    int index,
    MediaFile f, {
    QualityProfile profile = QualityProfile.auto,
    DeviceDecodeCaps caps = const DeviceDecodeCaps(),
    int? screenShortPx,
  }) {
    final t = FileTech.parse(f.fileName);
    final why = <String>[];
    var s = 0.0;

    final r = resRank(f.resolution);
    final cap = switch (profile) {
      QualityProfile.tv4k => 4,
      QualityProfile.weak => 2,
      QualityProfile.data => 1,
      QualityProfile.auto || QualityProfile.vsub => screenRank(screenShortPx),
    };

    if (f.status != null && f.status != 'present') {
      s -= 1000;
      why.add('file đang mất');
    }
    if (r > 0 && r <= cap) {
      s += 100 + r * 10;
      why.add('${f.resolution} vừa ${profile == QualityProfile.auto ? 'màn hình' : 'hồ sơ'}');
    } else if (r > cap) {
      s += 40 - (r - cap) * 15;
      why.add('${f.resolution} lớn hơn ${profile == QualityProfile.auto ? 'màn hình' : 'hồ sơ'}');
    }

    if (t.codec == 'hevc' && !caps.hevc) {
      s -= 300;
      why.add('máy không giải mã HEVC');
    }
    if (t.codec == 'av1' && !caps.av1) {
      s -= 300;
      why.add('máy không giải mã AV1');
    }

    if (profile == QualityProfile.weak) {
      if (t.codec == 'h264') {
        s += 40;
        why.add('H.264 nhẹ cho box yếu');
      } else if (t.codec == 'hevc' || t.codec == 'av1') {
        s -= 20;
      }
      if (t.hdr != 'sdr') {
        s -= 60;
        why.add('tránh HDR/DV trên box yếu');
      }
      if (t.source == 'remux') {
        s -= 80;
        why.add('tránh Remux (bitrate rất cao)');
      }
    }

    if (profile == QualityProfile.tv4k) {
      if (t.source == 'remux' || t.source == 'bluray') {
        s += 25;
        why.add('nguồn BluRay / Remux');
      }
      if (t.hdr != 'sdr' && caps.hdr && (t.hdr != 'dv' || caps.dv)) {
        s += 15;
        why.add(_hdrLabels[t.hdr] ?? 'HDR');
      }
    }

    if (profile == QualityProfile.data && (f.size ?? 0) > 0) {
      final gb = f.size! / 1e9;
      s -= (gb * 8).clamp(0.0, 80.0);
      why.add('ưu tiên bản nhẹ');
    }

    final hasViet = (f.subUrl != null && f.subUrl!.isNotEmpty) || _reVietSub.hasMatch(f.fileName);
    if (hasViet) {
      s += profile == QualityProfile.vsub ? 60 : 8;
      if (profile == QualityProfile.vsub) why.add('có phụ đề Việt');
    }

    return ScoredVersion(index: index, score: s, reasons: why);
  }

  static ScoredVersion best(
    List<MediaFile> files, {
    QualityProfile profile = QualityProfile.auto,
    DeviceDecodeCaps caps = const DeviceDecodeCaps(),
    int? screenShortPx,
  }) {
    var bestItem = const ScoredVersion(index: 0, score: double.negativeInfinity, reasons: []);
    for (var i = 0; i < files.length; i++) {
      final cur = score(i, files[i], profile: profile, caps: caps, screenShortPx: screenShortPx);
      if (cur.score > bestItem.score) bestItem = cur;
    }
    return bestItem;
  }

  static String formatLabel(MediaFile f, {int? fallbackNumber}) {
    final t = FileTech.parse(f.fileName);
    final sizeBytes = f.size ?? 0;
    final sizeText = sizeBytes <= 0
        ? ''
        : sizeBytes >= 1073741824
        ? '${(sizeBytes / 1073741824).toStringAsFixed(1)} GB'
        : '${(sizeBytes / 1048576).toStringAsFixed(0)} MB';
    return [
      f.resolution ?? (fallbackNumber != null ? 'Bản $fallbackNumber' : ''),
      _codecLabels[t.codec] ?? '',
      t.hdr != 'sdr' ? (_hdrLabels[t.hdr] ?? '') : '',
      _sourceLabels[t.source] ?? '',
      sizeText,
    ].where((s) => s.isNotEmpty).join(' · ');
  }
}
