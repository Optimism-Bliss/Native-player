import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../player/watch_sync.dart';
import '../util/log.dart';
import '../util/tv_mode.dart';

/// "Báo tập mới": the phone asks the server now and then, also while the app is closed, for new episodes of the shows
/// being followed, and shows them as notifications (EpisodeNews.kt, EpisodeNews in AppDelegate.swift). This side only
/// hands over where to ask.
class EpisodeNews {
  static const _channel = MethodChannel('torboxstrm/news');
  static const _prefsKey = 'news_on';

  /// Phones and tablets.
  static bool get available => (Platform.isAndroid || Platform.isIOS) && !isTvDevice;

  static bool on = true;

  /// The server asked: known once its page has said so, which older servers do not.
  static WatchTarget? _target;

  static Future<void> load() async => on = (await SharedPreferences.getInstance()).getBool(_prefsKey) ?? true;

  static Future<void> setOn(bool v) async {
    on = v;
    await (await SharedPreferences.getInstance()).setBool(_prefsKey, v);
    await (v ? _start() : _send('stop'));
  }

  /// The page is open with somebody signed in.
  static Future<void> use(WatchTarget target) async {
    _target = target;
    if (on) await _start();
  }

  static Future<void> _start() async {
    final t = _target;
    if (t == null) return;
    await _send('start', {'url': newsUrl(t.url).toString(), 'token': t.token});
  }

  /// Signed out, or another server: what was asked with is forgotten.
  static Future<void> forget() async {
    _target = null;
    await _send('forget');
  }

  @visibleForTesting
  static Uri newsUrl(Uri report) => report.replace(path: report.path.replaceFirst(RegExp(r'/report$'), '/news'));

  static Future<void> _send(String method, [Object? args]) async {
    if (!available) return;
    try {
      await _channel.invokeMethod<void>(method, args);
    } catch (e) {
      appLog('news: $method: $e');
    }
  }
}

/// Show in `torboxstrm://show?g=<group>`: a notification about it was tapped.
String? showFromLink(String raw) {
  final u = Uri.tryParse(raw.trim());
  if (u == null || u.scheme != 'torboxstrm' || u.host != 'show') return null;
  final g = u.queryParameters['g'] ?? '';
  return g.isEmpty || g.length > 300 ? null : g;
}
