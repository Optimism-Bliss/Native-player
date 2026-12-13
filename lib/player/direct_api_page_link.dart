import 'dart:async';

import '../api/torbox_api.dart';
import '../bridge.dart';
import '../util/log.dart';
import 'playback_controller.dart';

/// [PageLink] gọi thẳng JSON API của TorBox STRM bằng Bearer token, dùng thay
/// cho cầu nối JS WebView khi chạy hoàn toàn bằng giao diện Flutter native.
class DirectApiPageLink {
  DirectApiPageLink(this.api);

  final TorboxApiClient api;
  final StreamController<Object> _incoming = StreamController<Object>.broadcast();

  late final PageLink link = PageLink(incoming: _incoming.stream, send: _handleOutgoing);

  Future<void> _handleOutgoing(Map<String, Object?> event) async {
    final type = event['type'];
    final key = event['key'];
    if (key is! String || !isValidKey(key)) return;

    switch (type) {
      case 'subs':
        await _loadSubs(key);
      case 'subGet':
        final id = event['id'];
        if (id is String && id.isNotEmpty) {
          await _loadSubText(
            key,
            id,
            lang: event['lang'] as String?,
            label: event['label'] as String?,
          );
        }
      case 'subSearch':
        final langs = event['langs'] as String? ?? 'vi,en';
        await _searchSubs(key, langs);
      case 'progress':
        final pos = (event['pos'] as num?)?.toDouble() ?? 0;
        final dur = (event['dur'] as num?)?.toDouble() ?? 0;
        if (pos > 0) {
          unawaited(_sendProgress(key, pos, dur));
        }
      case 'closed':
        break;
    }
  }

  Future<void> _loadSubs(String key) async {
    try {
      final raw = await api.subsList(key);
      raw['type'] = 'subs';
      raw['v'] = 1;
      raw['key'] = key;
      _incoming.add(SubtitleList.parse(raw));
    } catch (e) {
      appLog('api subs error ($key): $e');
    }
  }

  Future<void> _loadSubText(String key, String id, {String? lang, String? label}) async {
    try {
      final raw = await api.subGet(key, id, lang: lang);
      raw['type'] = 'subText';
      raw['v'] = 1;
      raw['key'] = key;
      raw['id'] = id;
      if (label != null && (raw['label'] == null || raw['label'] == '')) {
        raw['label'] = label;
      }
      if (lang != null && (raw['lang'] == null || raw['lang'] == '')) {
        raw['lang'] = lang;
      }
      _incoming.add(SubtitleText.parse(raw));
    } catch (e) {
      appLog('api subGet error ($key/$id): $e');
    }
  }

  Future<void> _searchSubs(String key, String langs) async {
    try {
      final raw = await api.subsSearch(key, langs);
      raw['type'] = 'subSearch';
      raw['v'] = 1;
      raw['key'] = key;
      raw['langs'] = langs;
      _incoming.add(SubtitleSearch.parse(raw));
    } catch (e) {
      appLog('api subSearch error ($key): $e');
    }
  }

  Future<void> _sendProgress(String key, double pos, double dur) async {
    try {
      await api.postProgress(key, pos, dur);
    } catch (e) {
      appLog('api progress error ($key): $e');
    }
  }

  Future<void> dispose() => _incoming.close();
}
