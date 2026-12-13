import 'package:flutter_test/flutter_test.dart';
import 'package:torbox_strm_player/api/models.dart';
import 'package:torbox_strm_player/player/version_scorer.dart';

void main() {
  test('FileTech parses codec, HDR, source, and edition consistently', () {
    final dv = FileTech.parse('Dune.Part.Two.2024.2160p.UHD.BluRay.REMUX.HEVC.DoVi.mkv');
    expect(dv.codec, 'hevc');
    expect(dv.hdr, 'dv');
    expect(dv.source, 'remux');

    final av1 = FileTech.parse('Show.S01E01.1080p.WEB-DL.AV1.HDR10.mkv');
    expect(av1.codec, 'av1');
    expect(av1.hdr, 'hdr');
    expect(av1.source, 'webdl');
  });

  test('VersionScorer penalizes unsupported codecs and prefers matching quality profile', () {
    const f4kDv = MediaFile(
      key: 'aaaaaaaa11111111bbbbbbbb22222222',
      url: '/s/aaaaaaaa11111111bbbbbbbb22222222.mkv',
      fileName: 'Movie.2160p.BluRay.Remux.HEVC.DV.mkv',
      mediaType: 'movie',
      resolution: '2160p',
      status: 'present',
      size: 55000000000,
    );
    const f1080Av1 = MediaFile(
      key: 'cccccccc33333333dddddddd44444444',
      url: '/s/cccccccc33333333dddddddd44444444.mkv',
      fileName: 'Movie.1080p.WEB-DL.AV1.mkv',
      mediaType: 'movie',
      resolution: '1080p',
      status: 'present',
      size: 2500000000,
    );

    final tvBest = VersionScorer.best([f4kDv, f1080Av1], profile: QualityProfile.tv4k);
    expect(tvBest.index, 0);

    final weakBest = VersionScorer.best([f4kDv, f1080Av1], profile: QualityProfile.weak);
    expect(weakBest.index, 1);

    final noAv1 = VersionScorer.score(
      1,
      f1080Av1,
      profile: QualityProfile.auto,
      caps: const DeviceDecodeCaps(av1: false),
    );
    expect(noAv1.score, lessThan(0));
  });

  test('resolveMediaImageUrl handles TMDB, local:, mt:, and http URLs', () {
    final srv = Uri.parse('https://media.example.com/');
    expect(
      resolveMediaImageUrl(srv, '/abc.jpg', width: 'w342').toString(),
      'https://image.tmdb.org/t/p/w342/abc.jpg',
    );
    expect(
      resolveMediaImageUrl(srv, 'local:poster 1.jpg').toString(),
      'https://media.example.com/api/img/poster%201.jpg',
    );
    expect(
      resolveMediaImageUrl(srv, 'mt:12345').toString(),
      'https://media.example.com/api/jav-img?p=mt%3A12345',
    );
  });

  test('MediaGroupDetail parses files, progress map, and watched map', () {
    final d = MediaGroupDetail.fromMap({
      'key': 'tmdb|tv|42',
      'meta': {
        'title': 'Example Show',
        'year': 2025,
        'extra': {
          'genres': ['Drama', 'Sci-Fi'],
          'runtime': 50,
        },
      },
      'files': [
        {
          'key': '11111111222222223333333344444444',
          'url': '/s/11111111222222223333333344444444.mkv',
          'file_name': 'Show.S01E01.1080p.x265.mkv',
          'media_type': 'show',
          'season': 1,
          'episode': 1,
          'resolution': '1080p',
        },
      ],
      'progress': {
        '11111111222222223333333344444444': {'pos': 120.0, 'dur': 3000.0, 't': 1700000},
      },
      'watched': {'11111111222222223333333344444444': true},
    });

    expect(d.isShow, isTrue);
    expect(d.genres, ['Drama', 'Sci-Fi']);
    expect(d.files.length, 1);
    expect(d.progress['11111111222222223333333344444444']?.pos, 120.0);
    expect(d.watchedKeys.contains('11111111222222223333333344444444'), isTrue);
  });

  test('DiscoverPage, PlayOptionsResult, and WatchHistoryEntry parse safely', () {
    final dp = DiscoverPage.fromMap({
      'page': 1,
      'total_pages': 5,
      'items': [
        {
          'id': 693134,
          'kind': 'movie',
          'title': 'Dune: Part Two',
          'year': 2024,
          'rating': 8.3,
          'in_library': 2,
          'follow': {'status': 'watch_later'},
        },
      ],
    });
    expect(dp.hasMore, isTrue);
    expect(dp.items.single.libraryGroupKey, 'tmdb|movie|693134');
    expect(dp.items.single.followStatus, 'watch_later');

    final po = PlayOptionsResult.fromMap({
      'streams': [
        {
          'token': 'tok1',
          'filename': 'Movie.2160p.DV.mkv',
          'resolution': '2160p',
          'size': 2147483648,
          'provider': 'AIO',
          'cache': 'cached',
        },
      ],
    });
    expect(po.streams.single.cached, isTrue);
    expect(po.streams.single.token, 'tok1');

    final wh = WatchHistoryEntry.fromMap({
      'show': 'tmdb|movie|693134',
      'mid': 'tmdb|movie|693134',
      'kind': 'movie',
      'title': 'Dune: Part Two',
      'pos': 600.0,
      'dur': 1200.0,
      'completed': false,
    });
    expect(wh.fraction, 0.5);
  });
}
