import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:torbox_strm_player/player/media_controls.dart';
import 'package:torbox_strm_player/player/player_settings.dart';
import 'package:torbox_strm_player/player/player_settings_screen.dart';

void main() {
  const keys = 'Phím media và bảng âm lượng', lock = 'Điều khiển ngoài màn hình khoá';

  Future<void> open(WidgetTester t, String os) async {
    SharedPreferences.setMockInitialValues({});
    await PlayerSettings.load();
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('dev.fluttercommunity.plus/package_info'), (_) async => null);
    t.view.physicalSize = const Size(1000, 9000); // the whole list at once
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(MaterialApp(home: PlayerSettingsScreen(os: os)));
    await t.pump();
  }

  testWidgets('media keys: Windows has the setting, and it is kept', (t) async {
    await open(t, 'windows');
    expect(find.text(keys), findsOneWidget);
    expect(find.text(lock), findsNothing);
    await t.tap(find.widgetWithText(ChoiceChip, LockControls.untitled.label));
    await t.pump();
    expect(PlayerSettings.lockControls, LockControls.untitled);
    expect((await SharedPreferences.getInstance()).getString('ps_lock_controls'), 'untitled');
    PlayerSettings.lockControls = LockControls.full;
  });

  testWidgets('phones have the one for the lock screen, Linux neither', (t) async {
    for (final os in ['android', 'ios']) {
      await open(t, os);
      expect(find.text(lock), findsOneWidget, reason: os);
      expect(find.text(keys), findsNothing);
    }
    await open(t, 'linux');
    expect(find.text(lock), findsNothing);
    expect(find.text(keys), findsNothing);
  });
}
