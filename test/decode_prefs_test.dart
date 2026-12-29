import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:torbox_strm_player/player/tv_playback_prefs.dart';

void main() {
  test('phones copy decoded frames unless the viewer turned that off', () async {
    SharedPreferences.setMockInitialValues({});
    await TvPlaybackPrefs.load();
    expect(TvPlaybackPrefs.compat, true);
    await TvPlaybackPrefs.setCompat(false);
    await TvPlaybackPrefs.load();
    expect(TvPlaybackPrefs.compat, false);
  });
}
