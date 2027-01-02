import 'package:flutter_test/flutter_test.dart';
import 'package:torbox_strm_player/news/episode_news.dart';

void main() {
  test('asked next to where progress is reported', () {
    expect(EpisodeNews.newsUrl(Uri.parse('https://s.example:8443/api/watch/report')).toString(), 'https://s.example:8443/api/watch/news');
    expect(EpisodeNews.newsUrl(Uri.parse('https://s.example/report/api/watch/report')).path, '/report/api/watch/news');
  });

  test('show of a tapped notification', () {
    expect(showFromLink('torboxstrm://show?g=tmdb%7Ctv%7C106449'), 'tmdb|tv|106449');
    expect(showFromLink(Uri(scheme: 'torboxstrm', host: 'show', queryParameters: {'g': 'tv|凡人 & a|2026'}).toString()), 'tv|凡人 & a|2026');
    for (final bad in ['torboxstrm://show', 'torboxstrm://show?g=', 'https://show?g=a', 'torboxstrm://pair?g=a', 'torboxstrm://show?g=${'a' * 400}']) {
      expect(showFromLink(bad), isNull);
    }
  });
}
