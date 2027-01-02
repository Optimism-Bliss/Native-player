// Test branch only: "Báo tập mới" against news_host.py.
import 'dart:convert';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:torbox_strm_player/news/episode_news.dart';
import 'package:torbox_strm_player/player/watch_sync.dart';
import 'package:torbox_strm_player/util/links.dart';
import 'package:torbox_strm_player/util/log.dart';

const base = 'http://127.0.0.1:8766';
Future<String> ask(String path) async {
  final r = await (await HttpClient().getUrl(Uri.parse('$base$path'))).close();
  return utf8.decodeStream(r);
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  appLog('start');
  runApp(const MaterialApp(home: Scaffold(body: Center(child: Text('thử báo tập mới')))));
  await AppLinks.init();
  for (final l in AppLinks.take((_) => true)) {
    await ask('/note?m=${Uri.encodeComponent('LINK lúc mở: ${showFromLink(l)}')}');
  }
  AppLinks.stream.listen((l) => ask('/note?m=${Uri.encodeComponent('LINK đang chạy: ${showFromLink(l)}')}'));
  await EpisodeNews.load();
  final mode = (await ask('/mode')).trim();
  await ask('/note?m=${Uri.encodeComponent('APP mở, chế độ $mode, có thông báo ${EpisodeNews.available}')}');
  final t = WatchTarget.parse({'url': '$base/api/watch/report', 'token': 'w2.0.0.1.abc'}, Uri.parse(base))!;
  if (mode == 'off') {
    await EpisodeNews.setOn(false);
  } else {
    await EpisodeNews.use(t);
  }
  await ask('/note?m=xong');
  if (!Platform.isIOS) return;
  for (var i = 0; i < 30; i++) {
    await Future<void>.delayed(const Duration(seconds: 3));
    final r = await const MethodChannel('torboxstrm/news').invokeMethod<String>('delivered');
    await ask('/note?m=${Uri.encodeComponent('ĐÃ GIAO $r')}');
    if (r!.split('; ').length > 1) break;
  }
}
