import 'dart:convert';

import 'package:media_kit/media_kit.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Audio / subtitle chosen by hand in one episode, reused for the next episodes of the same show.
///
/// Keyed by the show's group key from the page (`group` in the play message). Only choices the viewer
/// made in the track sheets are stored; tracks picked automatically (language preference in the player
/// settings) are not. Tracks are matched by language + title first, then language, then position, because
/// track ids differ between files.
class SeriesTrackChoice {
  const SeriesTrackChoice({
    this.audioLang,
    this.audioTitle,
    this.audioIndex,
    this.sub,
    this.subLang,
    this.subTitle,
    this.subIndex,
    this.serverLabel,
  });

  final String? audioLang;
  final String? audioTitle;

  /// position among the file's real audio tracks
  final int? audioIndex;

  /// 'off' | 'embedded' | 'server' (null: never chosen)
  final String? sub;
  final String? subLang;
  final String? subTitle;
  final int? subIndex;

  /// label of the server subtitle (addon / OpenSubtitles…) — its id differs per episode
  final String? serverLabel;

  bool get hasAudio =>
      audioLang != null || audioTitle != null || audioIndex != null;

  SeriesTrackChoice copyWith({
    String? audioLang,
    String? audioTitle,
    int? audioIndex,
    bool audio = false,
    String? sub,
    String? subLang,
    String? subTitle,
    int? subIndex,
    String? serverLabel,
    bool subtitle = false,
  }) => SeriesTrackChoice(
    audioLang: audio ? audioLang : this.audioLang,
    audioTitle: audio ? audioTitle : this.audioTitle,
    audioIndex: audio ? audioIndex : this.audioIndex,
    sub: subtitle ? sub : this.sub,
    subLang: subtitle ? subLang : this.subLang,
    subTitle: subtitle ? subTitle : this.subTitle,
    subIndex: subtitle ? subIndex : this.subIndex,
    serverLabel: subtitle ? serverLabel : this.serverLabel,
  );

  Map<String, Object?> toJson() => {
    'al': audioLang,
    'at': audioTitle,
    'ai': audioIndex,
    's': sub,
    'sl': subLang,
    'st': subTitle,
    'si': subIndex,
    'sv': serverLabel,
  };

  static SeriesTrackChoice? fromJson(Object? j) {
    if (j is! Map) return null;
    String? s(String k) => j[k] is String ? j[k] as String : null;
    int? i(String k) => j[k] is int ? j[k] as int : null;
    return SeriesTrackChoice(
      audioLang: s('al'),
      audioTitle: s('at'),
      audioIndex: i('ai'),
      sub: s('s'),
      subLang: s('sl'),
      subTitle: s('st'),
      subIndex: i('si'),
      serverLabel: s('sv'),
    );
  }

  // ---------------- storage ----------------

  static const _prefix = 'series_tracks:';
  static const _orderKey = 'series_tracks_order';

  /// Shows remembered at most; the least recently used are dropped.
  static const keep = 300;

  static Future<SeriesTrackChoice?> load(String group) async {
    if (group.isEmpty) return null;
    final p = await SharedPreferences.getInstance();
    final raw = p.getString('$_prefix$group');
    if (raw == null) return null;
    try {
      return fromJson(jsonDecode(raw));
    } catch (_) {
      return null;
    }
  }

  static Future<void> save(String group, SeriesTrackChoice c) async {
    if (group.isEmpty) return;
    final p = await SharedPreferences.getInstance();
    await p.setString('$_prefix$group', jsonEncode(c.toJson()));
    final order = (p.getStringList(_orderKey) ?? [])..remove(group);
    order.add(group);
    while (order.length > keep) {
      await p.remove('$_prefix${order.removeAt(0)}');
    }
    await p.setStringList(_orderKey, order);
  }

  // ---------------- matching ----------------

  static String _norm(String? s) => (s ?? '').trim().toLowerCase();

  /// Same language family ("vi" / "vie" / "vietnamese").
  static bool sameLang(String? a, String? b) {
    final x = _norm(a), y = _norm(b);
    if (x.isEmpty || y.isEmpty) return false;
    if (x == y) return true;
    String base(String l) => l.length >= 2 ? l.substring(0, 2) : l;
    const iso3 = {
      'vie': 'vi',
      'eng': 'en',
      'jpn': 'ja',
      'kor': 'ko',
      'chi': 'zh',
      'zho': 'zh',
      'chs': 'zh',
      'cht': 'zh',
      'tha': 'th',
      'fre': 'fr',
      'fra': 'fr',
      'spa': 'es',
      'ger': 'de',
      'deu': 'de',
    };
    return base(iso3[x] ?? x) == base(iso3[y] ?? y);
  }

  /// Best track among [tracks] for the remembered (language, title, position).
  static T? pick<T>(
    List<T> tracks,
    String? Function(T) lang,
    String? Function(T) title,
    String? wantLang,
    String? wantTitle,
    int? wantIndex,
  ) {
    if (tracks.isEmpty) return null;
    if (wantLang != null || wantTitle != null) {
      final both = tracks.where(
        (t) =>
            sameLang(lang(t), wantLang) &&
            _norm(title(t)) == _norm(wantTitle) &&
            _norm(wantTitle).isNotEmpty,
      );
      if (both.isNotEmpty) return both.first;
      if (wantLang != null) {
        final byLang = tracks
            .where((t) => sameLang(lang(t), wantLang))
            .toList();
        if (byLang.length == 1) return byLang.first;
        if (byLang.isNotEmpty) {
          // several tracks in that language: the one at the remembered position if it is one of them
          if (wantIndex != null &&
              wantIndex < tracks.length &&
              byLang.contains(tracks[wantIndex])) {
            return tracks[wantIndex];
          }
          return byLang.first;
        }
      }
      // language not in this file: do not guess by position
      if (wantLang != null) return null;
    }
    if (wantIndex != null && wantIndex < tracks.length) {
      return tracks[wantIndex];
    }
    return null;
  }

  static List<AudioTrack> realAudio(Tracks t) =>
      t.audio.where((a) => a.id != 'auto' && a.id != 'no').toList();
}
