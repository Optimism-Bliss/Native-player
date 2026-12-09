import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:torbox_strm_player/player/player_settings.dart';

void main() {
  test('brightness / volume / rate are remembered across launches; switches default on', () async {
    SharedPreferences.setMockInitialValues({});
    await PlayerSettings.load();
    expect(PlayerSettings.rememberBrightness && PlayerSettings.rememberVolume && PlayerSettings.rememberRate, true);
    expect(PlayerSettings.dlnaCast, false, reason: 'DLNA là tuỳ chọn, mặc định tắt');
    expect(PlayerSettings.lastVolume, isNull);

    PlayerSettings.lastBrightness = 0.35;
    PlayerSettings.lastVolume = 62;
    PlayerSettings.lastRate = 1.5;
    PlayerSettings.rememberRate = false;
    await PlayerSettings.saveLast();
    await PlayerSettings.save();

    PlayerSettings.lastBrightness = PlayerSettings.lastVolume = PlayerSettings.lastRate = null;
    await PlayerSettings.load();
    expect(PlayerSettings.lastBrightness, 0.35);
    expect(PlayerSettings.lastVolume, 62);
    expect(PlayerSettings.lastRate, 1.5);
    expect(PlayerSettings.rememberRate, false);

    PlayerSettings.lastBrightness = null;
    await PlayerSettings.saveLast();
    await PlayerSettings.load();
    expect(PlayerSettings.lastBrightness, isNull);
  });
}
