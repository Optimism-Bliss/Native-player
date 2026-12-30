// Lock screen probe (test branch only): locks the emulator, presses the media keys of the system, unlocks again.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:path_provider/path_provider.dart';
import 'package:torbox_strm_player/player/player_settings.dart';
import 'package:torbox_strm_player/player/subtitle_style.dart';
import 'package:torbox_strm_player/player/tv_playback_prefs.dart';
import 'package:torbox_strm_player/theme.dart';
import 'package:torbox_strm_player/util/log.dart';

import 'main.dart';

int bad = 0;
Future<void> check(String what, bool ok) async {
  if (!ok) bad++;
  await log('${ok ? 'OK  ' : 'HONG'} $what');
}

Future<void> cmd(String x, [int ms = 2500]) async {
  await host('cmd', {'x': x});
  await wait(ms);
}

/// Whether the film moves on, with what mpv says about the picture.
Future<bool> moving(String when, [int ms = 2000]) async {
  final a = double.tryParse(await prop('time-pos')) ?? -1;
  await wait(ms);
  final b = double.tryParse(await prop('time-pos')) ?? -1;
  await log('$when: $a -> $b vid=${await prop('vid')} vo=${await prop('current-vo')} wid=${await prop('wid') == '0' ? 0 : 'có'} '
      'hwdec=${await prop('hwdec-current')} w=${await prop('video-params/w')} ao=${await prop('current-ao')} life=${WidgetsBinding.instance.lifecycleState?.name}');
  return b - a > ms / 1000 * 0.6 && b - a < ms / 1000 * 1.6;
}

Future<void> scenario() async {
  await wait(1500);
  await openPlayer(['wide.mkv', 'scope.mkv'], start: const Duration(seconds: 15));
  final dir = (await getApplicationSupportDirectory()).path;
  await mpv.setProperty('log-file', '$dir/mpv.log');
  await check('phát trong app', await moving('app'));
  await cmd('dump-1');

  await cmd('lock', 3000);
  await check('khoá máy thì dừng', !await moving('khoá'));
  await cmd('peek', 1500);
  await shot('khoa_dung');
  await cmd('lock', 1500);
  await cmd('play', 3000);
  await check('▶ khi khoá: tiếng chạy', await moving('khoá ▶'));
  await check('không còn hình', await prop('vid') == 'no' && (await prop('current-vo')).isEmpty);
  await cmd('dump-2', 20000);
  await check('vẫn chạy sau 20 giây', await moving('khoá 20s', 4000));
  await cmd('peek', 1500);
  await shot('khoa_phat');
  await cmd('lock', 1000);
  await cmd('pause', 1500);
  await check('⏸ khi khoá', !await moving('khoá ⏸'));
  await cmd('play', 2000);
  await cmd('wake', 4000);
  await check('mở khoá: có hình', await moving('mở khoá') && await prop('vid') == '1' && (await prop('video-params/w')) == '1280');
  await shot('mo_khoa');
  await measure('sau mở khoá', () async {}, ms: 3000);

  await cmd('lock', 3000);
  await cmd('next', 8000);
  await check('tập sau khi khoá', await moving('khoá, tập 2') && player.state.playlist.medias.first.uri.contains('scope'));
  await cmd('wake', 4000);
  await check('tập 2 có hình', await moving('tập 2 mở khoá') && (await prop('video-params/w')) == '1920');
  await shot('tap2');
  await player.seek(const Duration(seconds: 5));

  // off the screen for long: Android takes the surface away
  await player.pause();
  await wait(500);
  await cmd('home', 1500);
  await cmd('play', 5000);
  await check('▶ từ thông báo khi về màn hình chính', await moving('home ▶'));
  await cmd('shade', 2500);
  await shot('thong_bao');
  await cmd('front', 4000);
  await check('về app: có hình', await moving('về app') && await prop('vid') == '1');
  await shot('ve_app');

  // small window, then locked
  await player.seek(const Duration(seconds: 5));
  await player.play();
  await wait(1500);
  await cmd('home', 6000);
  await check('PiP chạy', await moving('PiP') && await prop('vid') == '1');
  await shot('pip');
  await cmd('lock', 6000);
  await check('khoá khi PiP thì dừng', !await moving('PiP khoá'));
  await cmd('play', 3000);
  await check('▶ khi PiP khoá', await moving('PiP khoá ▶'));
  await cmd('wake', 4000);
  await check('mở khoá: PiP có hình', await moving('PiP mở khoá') && await prop('vid') == '1');
  await shot('pip_mo_khoa');
  await cmd('front', 3000);
  await check('từ PiP về app', await moving('PiP về app'));
  await shot('pip_ve_app');

  // closed while locked, without a press before (as in every version so far)
  await cmd('lock', 3000);
  nav.currentState!.pop();
  await wait(2500);
  await cmd('wake', 3000);
  await log('đóng phim khi khoá, chưa bấm gì: app còn sống');
  await openPlayer(['wide.mkv'], start: const Duration(seconds: 15));
  await check('phim sau có hình', await moving('phim sau'));

  for (var i = 0; i < 4; i++) {
  // closed while only the sound was on: the next film has a picture
  await cmd('lock', 3000);
  await cmd('play', 2500);
  nav.currentState!.pop();
  await wait(1500);
  await cmd('wake', 2500);
  if (i == 0) await cmd('dump-3');
  await openPlayer(['wide.mkv'], start: const Duration(seconds: 15));
  await check('phim sau có hình', await moving('phim sau') && await prop('vid') == '1' && (await prop('video-params/w')) == '1280');
  await shot('phim_sau');
  }
  nav.currentState!.pop();
  await wait(1500);
  await cmd('dump-4');
  await mpv.setProperty('log-file', '');
}

Future<void> upload(String name, String path) async {
  try {
    final r = await HttpClient().postUrl(Uri.parse('$base/$name'));
    final data = await File(path).readAsBytes();
    r.contentLength = data.length;
    r.add(data);
    await (await r.close()).drain<void>();
  } catch (e) {
    await log('upload $name: $e');
  }
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();
  androidLogDir = (await getApplicationSupportDirectory()).path;
  await SubtitleStyle.load();
  await PlayerSettings.load();
  try {
    final r = await (await HttpClient().getUrl(Uri.parse('$base/renderer.txt'))).close();
    await TvPlaybackPrefs.setCompat((await utf8.decodeStream(r)).trim() == 'copy');
  } catch (_) {}
  runApp(MaterialApp(navigatorKey: nav, theme: buildTheme(), debugShowCheckedModeBanner: false, home: const Scaffold(backgroundColor: Colors.black)));
  try {
    await scenario();
  } catch (e, s) {
    bad++;
    await log('FAILED $e\n$s');
  }
  await upload('mpv.log', '$androidLogDir/mpv.log');
  await upload('app.log', logFilePath);
  await log('KET QUA: $bad mục hỏng');
  await host('done');
}
