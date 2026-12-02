import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:torbox_strm_player/player/series_tracks.dart';

typedef T = ({String? lang, String? title});

void main() {
  T t(String? lang, String? title) => (lang: lang, title: title);
  T? pick(List<T> l, String? lang, String? title, int? idx) =>
      SeriesTrackChoice.pick<T>(l, (x) => x.lang, (x) => x.title, lang, title, idx);

  test('khớp ngôn ngữ + tên trước, rồi ngôn ngữ, rồi vị trí', () {
    final a = [t('kor', 'Original'), t('vie', 'Thuyết minh'), t('vie', 'Lồng tiếng')];
    expect(pick(a, 'vi', 'Lồng tiếng', 1), a[2]);
    // tập sau đặt tên khác: cùng ngôn ngữ, đúng vị trí đã chọn
    final b = [t('kor', null), t('vie', 'TM'), t('vie', 'LT')];
    expect(pick(b, 'vie', 'Lồng tiếng', 2), b[2]);
    // chỉ một track tiếng Việt
    expect(pick([t('kor', null), t('vi', null)], 'vie', 'x', 0)!.lang, 'vi');
    // file không có ngôn ngữ đã chọn: không đoán theo vị trí
    expect(pick([t('kor', null), t('eng', null)], 'vie', null, 1), isNull);
    // chỉ nhớ vị trí (track không ghi ngôn ngữ)
    expect(pick([t(null, null), t(null, null)], null, null, 1), isNotNull);
  });

  test('lưu / đọc theo bộ, giới hạn số bộ nhớ', () async {
    SharedPreferences.setMockInitialValues({});
    await SeriesTrackChoice.save('tv|a|1', const SeriesTrackChoice(audioLang: 'vie', sub: 'off'));
    final c = await SeriesTrackChoice.load('tv|a|1');
    expect(c!.audioLang, 'vie');
    expect(c.sub, 'off');
    expect(await SeriesTrackChoice.load('tv|b|2'), isNull);
    expect(await SeriesTrackChoice.load(''), isNull);
    for (var i = 0; i < SeriesTrackChoice.keep + 5; i++) {
      await SeriesTrackChoice.save('g$i', const SeriesTrackChoice(sub: 'off'));
    }
    expect(await SeriesTrackChoice.load('tv|a|1'), isNull, reason: 'bộ cũ nhất bị bỏ');
    expect(await SeriesTrackChoice.load('g${SeriesTrackChoice.keep + 4}'), isNotNull);
  });

  test('ngôn ngữ cùng họ', () {
    expect(SeriesTrackChoice.sameLang('vie', 'vi'), isTrue);
    expect(SeriesTrackChoice.sameLang('chi', 'zh'), isTrue);
    expect(SeriesTrackChoice.sameLang('eng', 'vi'), isFalse);
    expect(SeriesTrackChoice.sameLang(null, 'vi'), isFalse);
  });
}
