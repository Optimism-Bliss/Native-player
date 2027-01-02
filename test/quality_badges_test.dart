import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:torbox_strm_player/bridge.dart';
import 'package:torbox_strm_player/player/widgets/quality_badges.dart';

AudioTrack _audio(String codec, {int? channels, String? title}) => AudioTrack('1', title, 'en', codec: codec, audiochannels: channels);

void main() {
  test('picture: what the decoder says, HDR10+ from the name', () {
    expect('${pictureBadge(w: 3840, h: 1600, gamma: 'pq', dolbyVision: true)}', '4K DOLBY VISION');
    expect(pictureBadge(w: 3840, h: 2160, gamma: 'pq'), const QualityBadge('4K', 'HDR10', QualityGlow.hdr));
    expect(
      pictureBadge(w: 3840, h: 2160, gamma: 'pq', name: 'Film.2024.2160p.HDR10Plus.mkv'),
      const QualityBadge('4K', 'HDR10+', QualityGlow.hdr10Plus),
    );
    expect('${pictureBadge(w: 1920, h: 1080, gamma: 'bt.1886', name: 'Film.HDR10+.mkv')}', '1080p', reason: 'the picture is SDR whatever the name says');
    expect(pictureBadge(), isNull);
  });

  test('sound: Atmos and DTS:X only where the codec can carry them', () {
    const name = 'Film.2024.2160p.TrueHD.Atmos.7.1.mkv';
    expect(soundBadge(_audio('truehd', channels: 8), name: name), const QualityBadge('TrueHD', 'ATMOS', QualityGlow.atmos));
    expect('${soundBadge(_audio('ac3', channels: 2), name: name)}', 'DD 2.0', reason: 'another track of the same file');
    expect('${soundBadge(_audio('eac3', channels: 6), name: name, main: false)}', 'DD+ 5.1');
    expect('${soundBadge(_audio('eac3', channels: 6, title: 'English Atmos'), main: false)}', 'DD+ ATMOS');
    expect('${soundBadge(_audio('dts', channels: 8), name: 'A.DTS-HD.MA.7.1.mkv')}', 'DTS-HD 7.1');
    expect('${soundBadge(_audio('dts', channels: 8), name: 'A.DTS-X.7.1.mkv')}', 'DTS:X');
    expect('${soundBadge(_audio('aac', channels: 2))}', 'AAC 2.0');
    expect(soundBadge(null), isNull);
  });

  test('a version in the list: from its name', () {
    String of(String name) => nameBadges(name).join(' | ');
    expect(of('PikPak · Film.2024.2160p.BluRay.REMUX.DV.HDR.TrueHD.Atmos.7.1.mkv · 62 GB'), '4K DOLBY VISION | TrueHD ATMOS');
    expect(of('Film.2024.2160p.WEB-DL.HDR10+.DDP5.1.H.265.mkv'), '4K HDR10+ | DD+');
    expect(of('Film.2019.1080p.BluRay.x264.DTS-HD.MA.mkv'), '1080p | DTS-HD');
    expect(of('tap 12'), '');
  });

  test('the page names the file; an older one does not', () {
    final server = Uri.parse('https://a.example/');
    final raw = {'key': '0123456789abcdef0123456789abcdef', 'url': 'https://a.example/s/0123456789abcdef0123456789abcdef.mkv', 'title': 'T'};
    expect(PlayRequest.item(raw, server).file, isNull);
    expect(PlayRequest.item({...raw, 'file': 'Film.Atmos.mkv'}, server).file, 'Film.Atmos.mkv');
  });
}
