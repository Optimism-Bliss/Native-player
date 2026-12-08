import 'package:flutter_test/flutter_test.dart';
import 'package:torbox_strm_player/bridge.dart';
import 'package:torbox_strm_player/player/hdr/alt_pick.dart';

AltOption lib(String l) => AltOption(label: l, url: Uri.parse('https://x/s/$l'), library: true);
AltOption st(String l, {bool cached = true}) => AltOption(label: l, token: 't$l', cached: cached);

void main() {
  test('Dolby Vision alone looks like profile 5; with HDR10 / HLG it does not', () {
    expect(looksDvOnly('2160p · HEVC · DV · 12 GB'), true);
    expect(looksDvOnly('2160p WEB-DL DoVi'), true);
    expect(looksDvOnly('Dolby Vision 4K'), true);
    expect(looksDvOnly('2160p · DV · HDR10 · 20 GB'), false);
    expect(looksDvOnly('2160p DV HDR'), false);
    expect(looksDvOnly('1080p · x265 · 2 GB'), false);
    expect(looksDvOnly('DVDRip 480p'), false); // "DVD" is not Dolby Vision
  });

  test('skips Dolby Vision only, prefers library and the same resolution', () {
    final alts = Alternatives(
      key: 'k',
      library: [lib('2160p · DV · 12 GB'), lib('1080p · x265 · 3 GB')],
      streams: [st('2160p · HDR10 · 15 GB')],
    );
    expect(pickCompatibleAlternative(alts, currentLabel: '2160p · DV · 12 GB')!.label, '1080p · x265 · 3 GB');
  });

  test('a cached addon stream when the library has nothing usable; uncached ones are skipped', () {
    final alts = Alternatives(
      key: 'k',
      library: [lib('2160p DV')],
      streams: [st('2160p HDR10', cached: false), st('2160p DV HDR10'), st('1080p SDR')],
    );
    expect(pickCompatibleAlternative(alts, currentLabel: '2160p DV', hdrDisplay: true)!.label, '2160p DV HDR10');
    // resolution matters more than HDR vs SDR (the player tone-maps HDR10 on an SDR screen)
    expect(pickCompatibleAlternative(alts, currentLabel: '2160p DV')!.label, '2160p DV HDR10');
  });

  test('nothing usable gives null', () {
    expect(pickCompatibleAlternative(Alternatives(key: 'k', library: [lib('2160p DV')])), null);
    expect(pickCompatibleAlternative(const Alternatives(key: 'k')), null);
  });
}
