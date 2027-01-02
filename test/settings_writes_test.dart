// ignore_for_file: depend_on_referenced_packages
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:torbox_strm_player/player/picture_tuning.dart';
import 'package:torbox_strm_player/player/player_settings.dart';
import 'package:torbox_strm_player/player/subtitle_style.dart';
import 'package:torbox_strm_player/player/widgets/subtitle_style_sheet.dart';

/// The preferences on disk, counting how often they are written: Windows and Linux write all of them each time, on the
/// UI thread.
class _Disk extends InMemorySharedPreferencesStore {
  _Disk() : super.empty();
  final written = <String>[];

  @override
  Future<bool> setValue(String type, String key, Object value) {
    written.add(key.replaceFirst('flutter.', ''));
    return super.setValue(type, key, value);
  }

  @override
  Future<bool> remove(String key) {
    written.add('-${key.replaceFirst('flutter.', '')}');
    return super.remove(key);
  }
}

void main() {
  late _Disk disk;
  setUp(() {
    SharedPreferences.resetStatic();
    SharedPreferencesStorePlatform.instance = disk = _Disk();
  });

  test('player settings: only what was changed is written, and it is there for the next start', () async {
    await PlayerSettings.load();
    PlayerSettings.seekBack = 15;
    await PlayerSettings.save();
    expect(disk.written, ['ps_seek_back']);
    await PlayerSettings.save();
    PlayerSettings.seekBack = 10;
    PlayerSettings.debugOverlay = true;
    await PlayerSettings.save();
    expect(disk.written, ['ps_seek_back', 'ps_seek_back', 'ps_debug']);
    PlayerSettings.seekBack = 60;
    PlayerSettings.debugOverlay = false;
    SharedPreferences.resetStatic();
    await PlayerSettings.load();
    expect((PlayerSettings.seekBack, PlayerSettings.debugOverlay), (10, true));
    PlayerSettings.debugOverlay = false;
  });

  test('two changes right after each other: the last one stays', () async {
    await PlayerSettings.load();
    PlayerSettings.subLang = 'en';
    final first = PlayerSettings.save();
    PlayerSettings.subLang = 'ja';
    await Future.wait([first, PlayerSettings.save()]);
    SharedPreferences.resetStatic();
    await PlayerSettings.load();
    expect(PlayerSettings.subLang, 'ja');
  });

  test('level, colours: nothing is written twice', () async {
    PlayerSettings.lastVolume = 62;
    await PlayerSettings.saveLast();
    await PlayerSettings.saveLast();
    expect(disk.written, ['ps_last_volume']);
    disk.written.clear();
    for (final b in [1, 2, 2]) {
      await PictureTuning(brightness: b).save('bo-a');
    }
    expect(disk.written, ['picture:bo-a', 'picture_order', 'picture:bo-a']);
    await const PictureTuning().save('bo-b');
    expect(disk.written, hasLength(3));
  });

  testWidgets('a slider writes where it is let go, at once: the app may be closed right after', (t) async {
    await SubtitleStyle.load();
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(builder: (context) => TextButton(onPressed: () => showSubtitleStyleSheet(context, null), child: const Text('mở'))),
        ),
      ),
    );
    await t.tap(find.text('mở'));
    await t.pumpAndSettle();
    final drag = await t.startGesture(t.getCenter(find.byType(Slider).first));
    for (var i = 0; i < 10; i++) {
      await drag.moveBy(const Offset(12, 0));
      await t.pump();
    }
    final seen = SubtitleStyle.current.scale;
    expect(seen, greaterThan(1.5), reason: 'the film shows it while the finger is still down');
    expect(disk.written, isEmpty);
    await drag.up();
    await t.idle(); // no time passes, no frame is drawn
    expect(disk.written, ['sub_style_scale']);
    expect((await disk.getAll())['flutter.sub_style_scale'], SubtitleStyle.current.scale);

    // the sheet goes away under the finger
    final again = await t.startGesture(t.getCenter(find.byType(Slider).first));
    await again.moveBy(const Offset(-90, 0));
    await t.pump();
    await t.pumpWidget(const SizedBox());
    await t.idle();
    expect((await disk.getAll())['flutter.sub_style_scale'], SubtitleStyle.current.scale);
    expect(SubtitleStyle.current.scale, lessThan(seen));
    await again.cancel();
    SubtitleStyle.current = const SubtitleStyle();
  });
}
