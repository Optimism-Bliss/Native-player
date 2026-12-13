import 'package:flutter_test/flutter_test.dart';
import 'package:torbox_strm_player/bridge.dart';
import 'package:torbox_strm_player/cast/dlna/compat.dart';

AltOption lib(String l) => AltOption(label: l, url: Uri.parse('https://x/s/a'), library: true);
AltOption st(String l, {bool cached = true}) => AltOption(label: l, token: 't', cached: cached);

void main() {
  test('H.264 1080p beats 4K HEVC Dolby Vision', () {
    expect(tvScore('Wonka.2023.1080p.WEB-DL.H.264-FLUX.mkv'), greaterThan(tvScore('Wonka.2023.2160p.WEB-DL.DV.HDR.H.265-FLUX.mkv')));
    expect(tvScore('Wonka.2023.720p.x264.mkv'), greaterThan(tvScore('Wonka.2023.1080p.x265.10bit.mkv')));
    expect(tvScore('Movie.1080p.x264.mkv'), greaterThan(0));
  });

  test('ranking: friendliest first, library on ties, uncached and the failed one left out', () {
    final alts = Alternatives(
      key: 'k',
      library: [lib('Wonka.2023.2160p.DV.HDR.H.265.mkv'), lib('Wonka.2023.1080p.x265.10bit.mkv')],
      streams: [st('Wonka 1080p WEB H264'), st('Wonka 720p x264', cached: false)],
    );
    final r = rankForTv(alts, failedLabel: 'Wonka.2023.2160p.DV.HDR.H.265.mkv');
    expect(r.map((o) => o.label), ['Wonka 1080p WEB H264', 'Wonka.2023.1080p.x265.10bit.mkv']);
  });
}
