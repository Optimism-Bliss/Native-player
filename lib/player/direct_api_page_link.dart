import 'dart:async';

import '../api/torbox_api.dart';
import '../bridge.dart';
import '../util/log.dart';
import 'playback_controller.dart';

/// [PageLink] gọi thẳng JSON API của TorBox STRM bằng Bearer token, dùng thay
/// cho cầu nối JS WebView cho cả trình phát nội bộ lẫn `TvSession` trên LAN.
class DirectApiPageLink {
  DirectApiPageLink(this.api);

  final TorboxApiClient api;
  final StreamController<Object> _incoming = StreamController<Object>.broadcast();

  late final PageLink link = PageLink(incoming: _incoming.stream, send: _handleOutgoing);

  Future<void> _handleOutgoing(Map<String, Object?> event) async {
    final type = event['type'];
    final key = event['key'];
    if (key is! String || !isValidKey(key)) return;

    final raw = await resolveRawEvent(event);
    if (raw == null) return;
    switch (type) {
      case 'subs':
        _incoming.add(SubtitleList.parse(raw));
      case 'subGet':
        _incoming.add(SubtitleText.parse(raw));
      case 'subSearch':
        _incoming.add(SubtitleSearch.parse(raw));
    }
  }

  /// Trả về bản đồ JSON chuẩn giao thức `TorBoxStrmBridge` cho cả player cục bộ
  /// và chuyển tiếp tới TV (`TvClient.page(...)`) không cần WebView trung gian.
  Future<Map<String, Object?>?> resolveRawEvent(Map<String, Object?> event) async {
    final type = event['type'];
    final key = event['key'];
    if (key is! String || !isValidKey(key)) return null;

    switch (type) {
      case 'subs':
        try {
          final raw = await api.subsList(key);
          raw['type'] = 'subs';
          raw['v'] = 1;
          raw['key'] = key;
          return raw;
        } catch (e) {
          appLog('api subs error ($key): $e');
          return null;
        }
      case 'subGet':
        final id = event['id'];
        if (id is! String || id.isEmpty) return null;
        try {
          final lang = event['lang'] as String?;
          final label = event['label'] as String?;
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
          return raw;
        } catch (e) {
          appLog('api subGet error ($key/$id): $e');
          return null;
        }
      case 'subSearch':
        final langs = event['langs'] as String? ?? 'vi,en';
        try {
          final raw = await api.subsSearch(key, langs);
          raw['type'] = 'subSearch';
          raw['v'] = 1;
          raw['key'] = key;
          raw['langs'] = langs;
          return raw;
        } catch (e) {
          appLog('api subSearch error ($key): $e');
          return null;
        }
      case 'progress':
        final pos = (event['pos'] as num?)?.toDouble() ?? 0;
        final dur = (event['dur'] as num?)?.toDouble() ?? 0;
        if (pos > 0) {
          unawaited(_sendProgress(key, pos, dur));
        }
        return null;
      default:
        return null;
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
