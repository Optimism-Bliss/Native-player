import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'connect_code.dart';
import 'news/episode_news.dart';
import 'player/mpv_library.dart';
import 'player/pip.dart';
import 'player/player_settings.dart';
import 'player/subtitle_style.dart';
import 'player/tv_playback_prefs.dart';
import 'screens/embedded_page.dart';
import 'settings.dart';
import 'util/app_channel.dart';
import 'util/links.dart';
import 'util/log.dart';
import 'util/start_marks.dart';
import 'util/tv_mode.dart';

/// Start of the app on phones, tablets and TV boxes, up to the first screen; returns the server set up before, if any.
///
/// The page begins to load before Flutter draws: most of what it takes is waiting for the network. On Android the very
/// first thing, from what [args] of MainActivity say. The questions to the device go out together; what the first screen
/// can do without comes after it ([_afterwards]).
Future<Uri?> startMobile(List<String> args) async {
  StartMarks.add('main');
  final facts = _facts(args);
  if (facts != null) {
    setRole(saved: facts['device_role'] as String?, looksTv: facts['tv'] == true);
    androidLogDir = facts['files'] as String?;
    final url = facts['server_url'], link = facts['link'];
    final server = url is String ? ServerStore.normalize(url) : null;
    if (server != null) _begin(server, link is String ? pageOfLink(link) : null);
  }
  await Future.wait([
    SharedPreferences.getInstance(),
    AppLinks.init(),
    if (facts == null) ...[detectTv(), _logFolder()],
  ]);
  // from here on the settings are in memory
  await TvPlaybackPrefs.load();
  await SubtitleStyle.load();
  await PlayerSettings.load();
  await EpisodeNews.load();
  var server = await ServerStore.load();
  // opened from a server code QR (torboxstrm://connect?c=...) before any server was set
  if (server == null) {
    for (final l in AppLinks.take((l) => codeFromLink(l) != null)) {
      final s = decodeServerCode(codeFromLink(l)!);
      if (s != null) {
        await ServerStore.save(s, viaCode: encodeServerCode(s));
        server = s;
      }
    }
  }
  if (server != null && !roleUnset && !isTvDevice) {
    // what opened the app leads to a page: that one is opened first
    final links = AppLinks.take((l) => pageOfLink(l) != null);
    if (facts == null) _begin(server, links.isEmpty ? null : pageOfLink(links.last));
  }
  await EmbeddedPage.opened;
  StartMarks.add('sẵn sàng');
  unawaited(_afterwards());
  return server;
}

void _begin(Uri server, String? next) {
  if (!roleUnset && !isTvDevice) EmbeddedPage.begin(server, next: next);
}

/// Android: what MainActivity.getDartEntrypointArgs knows about this start.
Map<String, Object?>? _facts(List<String> args) {
  if (!Platform.isAndroid || args.isEmpty) return null;
  try {
    return jsonDecode(args.first) as Map<String, Object?>;
  } on FormatException {
    return null;
  }
}

Future<void> _logFolder() async {
  try {
    // iOS, Documents: visible in the Files app (On My iPhone › TorBox STRM) to send the log
    androidLogDir = (await (Platform.isIOS ? getApplicationDocumentsDirectory() : getApplicationSupportDirectory())).path;
  } catch (_) {}
}

Future<void> _afterwards() async {
  await Pip.prepare();
  await WidgetsBinding.instance.waitUntilFirstFrameRasterized;
  StartMarks.add('khung đầu');
  await EmbeddedPage.settled;
  await Future<void>.delayed(const Duration(milliseconds: 700));
  appLog('start ${Platform.operatingSystem} ${Platform.operatingSystemVersion}');
  if (Platform.isAndroid) {
    // which build runs where, how much RAM is free, and why the previous run ended
    // (a TV box killed for memory leaves no error of its own in this log)
    try {
      final version = (await PackageInfo.fromPlatform()).version;
      final info = await appChannel.invokeMethod<String>('startInfo');
      appLog('start info: app $version, ${isTvDevice ? 'TV' : 'phone'}; $info');
    } catch (e) {
      appLog('start info: $e');
    }
  }
  await StartMarks.log();
  // the first film opens without waiting for it
  try {
    MpvLibrary.ensureInitialized();
  } catch (e) {
    appLog('mpv: $e');
  }
}
