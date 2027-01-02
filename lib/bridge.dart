// Contract between the TorBox STRM web UI and this app.
//
// The page calls `window.webviewAll.callHandler('torboxStrm', message)`; the
// handler is registered with an origin policy so only the configured server's
// main frame can reach it. Everything that arrives here is still validated:
// the app only opens the server's stable playback links (`/s/<key>.<ext>` for
// library files, `/x/<key>.<ext>` for addon sources), never arbitrary URLs.
//
// Messages back to the page go through `window.TorBoxStrmBridge.event(...)`.

import 'player/film_links.dart';
import 'player/watch_sync.dart';

const bridgeHandlerName = 'torboxStrm';
const bridgeVersion = 1;

// Library keys are 32 hex chars; addon sources use `x:<key>`.
final _keyPattern = RegExp(r'^[A-Za-z0-9_:.-]{8,160}$');

bool isValidKey(Object? key) => key is String && _keyPattern.hasMatch(key);
final _playPathPattern = RegExp(r'^/(s|x)/[A-Za-z0-9_-]{8,128}(\.[A-Za-z0-9]{1,8})?$');

String _clip(String s, int max) => s.length <= max ? s : '${s.substring(0, max)}…';

/// Page messages addressed to the open player, wherever it runs: this app, or the TV this phone controls.
const _playerMessages = <String, Object Function(Map)>{
  'subs': SubtitleList.parse,
  'subText': SubtitleText.parse,
  'subSearch': SubtitleSearch.parse,
  'subTr': SubtitleTranslation.parse,
  'subSync': SubtitleSync.parse,
  'alts': Alternatives.parse,
  'altUrl': AltUrl.parse,
  'soon': FilmSoon.parse,
};

bool isPlayerMessage(Object? type) => _playerMessages.containsKey(type);

/// The parsed message, null when it is not for the player. Throws [FormatException] when it must be rejected.
Object? parsePlayerMessage(Map raw) => _playerMessages[raw['type']]?.call(raw);

/// `{type:'soon', v:1, url}`: the page shows a film that is likely to be played next (its detail page is open, the
/// button is under the finger). Nothing is seen of it: the app only asks the server where the film is, so that ▶ does
/// not have to. Sources of addons (`/x/`) are left alone, asking for one may start a download there.
class FilmSoon {
  const FilmSoon(this.url);
  final Uri url;

  static FilmSoon parse(Map raw) {
    final url = raw['url'] is String ? Uri.tryParse(raw['url'] as String) : null;
    if (url == null || url.host.isEmpty || !url.path.startsWith('/s/') || !_playPathPattern.hasMatch(url.path)) {
      throw const FormatException('Link phát không thuộc TorBox STRM');
    }
    FilmLinks.instance.look(url, guess: true);
    return FilmSoon(url);
  }
}

class SubtitleRef {
  const SubtitleRef({required this.url, required this.label, this.language});
  final Uri url;
  final String label;
  final String? language;
}

class QueueItem {
  const QueueItem({required this.key, required this.url, required this.title, this.subtitle, this.mid, this.spec, this.file});
  final String key;
  final Uri url;
  final String title;
  final SubtitleRef? subtitle;

  /// Server's normalised media id (film / episode), independent of file, torrent or provider.
  final String? mid;

  /// Catalog / AIOStreams film or episode (`movie:<id>`, `tv:<id>:<s>:<e>`) for sources not in the library.
  final String? spec;

  /// Name of the file (servers from 2.6.2): says Atmos, DTS:X, HDR10+, which the streams do not.
  final String? file;
}

class PlayRequest {
  const PlayRequest({
    required this.queue,
    required this.index,
    required this.start,
    this.logo,
    this.group,
    this.watch,
    this.startDur = Duration.zero,
    this.title,
    this.poster,
  });
  final List<QueueItem> queue;
  final int index;
  final Duration start;

  /// Title logo (TMDB image) shown in the player's top bar.
  final Uri? logo;

  /// Show this queue belongs to (the page's group key), for per-show audio / subtitle memory.
  final String? group;

  /// Where the player reports progress itself (server API + token); null = old page, the page reports.
  final WatchTarget? watch;

  /// Length of the source the resume position [start] was saved on (another source may differ).
  final Duration startDur;

  /// Film / show name and poster path (to show the item in Continue Watching when it is not in the library).
  final String? title;
  final String? poster;

  /// Parses and validates a `play` message. Throws [FormatException] with a
  /// user-facing (Vietnamese) reason when the message must be rejected.
  static PlayRequest parse(Object? raw, Uri server) {
    if (raw is! Map) throw const FormatException('Lệnh phát không hợp lệ');
    if (raw['type'] != 'play') throw const FormatException('Lệnh không được hỗ trợ');
    if (raw['v'] != bridgeVersion) {
      throw const FormatException('Phiên bản web và app không khớp, hãy cập nhật app');
    }
    final queueRaw = raw['queue'];
    if (queueRaw is! List || queueRaw.isEmpty || queueRaw.length > 2000) {
      throw const FormatException('Danh sách phát trống');
    }
    final queue = [for (final item in queueRaw) _item(item, server)];
    final index = raw['index'];
    if (index is! int || index < 0 || index >= queue.length) {
      throw const FormatException('Vị trí trong danh sách phát không hợp lệ');
    }
    final start = raw['start'];
    final seconds = start is num && start.isFinite && start > 0 ? start.toDouble() : 0.0;
    // whatever opens the film (a window, the question which screen to play on) takes a moment: the server can use it
    FilmLinks.instance.look(queue[index].url);
    final logo = _httpUrl(raw['logo'], server);
    final sd = raw['startDur'];
    final meta = raw['meta'] is Map ? raw['meta'] as Map : const {};
    String? text(Object? v, int max) => v is String && v.trim().isNotEmpty ? _clip(v.trim(), max) : null;
    return PlayRequest(
      queue: queue,
      index: index,
      start: Duration(milliseconds: (seconds * 1000).round()),
      logo: logo != null && logo.scheme == 'https' ? logo : null,
      group: raw['group'] is String && (raw['group'] as String).isNotEmpty && (raw['group'] as String).length <= 300 ? raw['group'] as String : null,
      watch: WatchTarget.parse(raw['watch'], server),
      startDur: sd is num && sd.isFinite && sd > 0 ? Duration(milliseconds: (sd * 1000).round()) : Duration.zero,
      title: text(meta['title'], 200),
      poster: text(meta['poster'], 300),
    );
  }

  static QueueItem item(Object? raw, Uri server) => _item(raw, server);

  static QueueItem _item(Object? raw, Uri server) {
    if (raw is! Map) throw const FormatException('Mục phát không hợp lệ');
    final key = raw['key'];
    if (key is! String || !isValidKey(key)) {
      throw const FormatException('Khoá file không hợp lệ');
    }
    final url = _httpUrl(raw['url'], server);
    if (url == null || !_playPathPattern.hasMatch(url.path) || url.hasQuery || url.hasFragment) {
      throw const FormatException('Link phát không thuộc TorBox STRM');
    }
    final title = raw['title'];
    SubtitleRef? subtitle;
    final sub = raw['subtitle'];
    if (sub is Map) {
      final subUrl = _httpUrl(sub['url'], server);
      if (subUrl != null) {
        final label = sub['label'];
        final lang = sub['lang'];
        subtitle = SubtitleRef(
          url: subUrl,
          label: label is String && label.isNotEmpty ? _clip(label, 80) : 'Phụ đề',
          language: lang is String && lang.isNotEmpty ? _clip(lang, 16) : null,
        );
      }
    }
    final mid = raw['mid'];
    final spec = raw['spec'];
    final file = raw['file'];
    return QueueItem(
      key: key,
      url: url,
      title: title is String && title.trim().isNotEmpty ? _clip(title.trim(), 200) : 'TorBox STRM',
      subtitle: subtitle,
      mid: mid is String && mid.isNotEmpty && mid.length <= 300 ? mid : null,
      spec: spec is String && RegExp(r'^(movie:\d+|tv:\d+:\d+:\d+)$').hasMatch(spec) ? spec : null,
      file: file is String && file.isNotEmpty ? _clip(file, 300) : null,
    );
  }

  /// http(s) only, no embedded credentials, and no downgrade to plain HTTP
  /// when the server itself is served over HTTPS.
  static Uri? _httpUrl(Object? raw, Uri server) {
    if (raw is! String || raw.length > 4096) return null;
    final uri = Uri.tryParse(raw);
    if (uri == null || uri.host.isEmpty || uri.userInfo.isNotEmpty) return null;
    if (uri.scheme == 'https') return uri;
    if (uri.scheme == 'http' && server.scheme == 'http') return uri;
    return null;
  }
}

/// Windows, xem nhiều ô: `{type:'multiplay', v, items:[{key,url,title}]}` — 1 đến 4 video phát cùng lúc.
class MultiPlayRequest {
  const MultiPlayRequest(this.items);
  final List<QueueItem> items;

  static MultiPlayRequest parse(Object? raw, Uri server) {
    if (raw is! Map || raw['type'] != 'multiplay') throw const FormatException('Lệnh phát không hợp lệ');
    if (raw['v'] != bridgeVersion) throw const FormatException('Phiên bản web và app không khớp, hãy cập nhật app');
    final list = raw['items'];
    if (list is! List || list.isEmpty || list.length > 4) throw const FormatException('Chọn từ 1 đến 4 video');
    return MultiPlayRequest([for (final x in list) PlayRequest.item(x, server)]);
  }
}

/// Xem nhiều ô → "Đổi phim": kết quả tìm của trang `{type:'mvList', rid, items:[{group,title,sub}]}`.
class MvList {
  const MvList(this.rid, this.items);
  final String rid;
  final List<(String group, String title, String sub)> items;

  static MvList parse(Map raw) {
    final rid = raw['rid'];
    if (rid is! String) throw const FormatException('Thiếu mã yêu cầu');
    final list = raw['items'];
    return MvList(rid, [
      if (list is List)
        for (final x in list.take(60))
          if (x is Map && x['group'] is String && (x['group'] as String).isNotEmpty)
            (
              x['group'] as String,
              _clip((x['title'] is String ? x['title'] as String : '').trim().isEmpty ? x['group'] as String : (x['title'] as String).trim(), 160),
              _clip(x['sub'] is String ? x['sub'] as String : '', 80),
            ),
    ]);
  }
}

/// Xem nhiều ô → "Đổi phim": file sẽ phát của phim đã chọn `{type:'mvItem', rid, key, url, title}` (hoặc `error`).
class MvItem {
  const MvItem(this.rid, this.item, this.error);
  final String rid;
  final QueueItem? item;
  final String error;

  static MvItem parse(Map raw, Uri server) {
    final rid = raw['rid'];
    if (rid is! String) throw const FormatException('Thiếu mã yêu cầu');
    final err = raw['error'];
    if (err is String && err.isNotEmpty) return MvItem(rid, null, _clip(err, 200));
    return MvItem(rid, PlayRequest.item(raw, server), '');
  }
}

/// One subtitle the server offers for a file (`/api/subs`: uploads, addon
/// subtitles such as AIOStreams, a previously chosen online subtitle).
class ServerSubtitle {
  const ServerSubtitle({
    required this.id,
    required this.label,
    this.language,
    this.source,
    this.exactMatch = false,
    this.downloads,
    this.blocked = false,
  });
  final String id;
  final String label;
  final String? language;
  final String? source;

  /// Online search only: matches this exact release (moviehash), download
  /// count, and whether the provider is out of quota right now.
  final bool exactMatch;
  final int? downloads;
  final bool blocked;

  static ServerSubtitle? parse(Object? e) {
    if (e is! Map) return null;
    final id = e['id'];
    if (id is! String || id.isEmpty || id.length > 300) return null;
    final label = e['label'];
    final lang = e['lang'];
    final src = e['src'];
    final downloads = e['downloads'];
    return ServerSubtitle(
      id: id,
      label: label is String && label.isNotEmpty ? _clip(label, 90) : id,
      language: lang is String && lang.isNotEmpty ? _clip(lang, 16) : null,
      source: src is String && src.isNotEmpty ? _clip(src, 32) : null,
      exactMatch: e['match'] == true,
      downloads: downloads is num ? downloads.toInt() : null,
      blocked: e['blocked'] == true,
    );
  }
}

/// `{type:'subSearch', v:1, key, results, note, langs}`: online search results.
class SubtitleSearch {
  const SubtitleSearch({required this.key, required this.results, this.note = '', this.languages = ''});
  final String key;
  final List<ServerSubtitle> results;
  final String note;
  final String languages;

  static SubtitleSearch parse(Map raw) {
    final key = raw['key'];
    if (!isValidKey(key)) throw const FormatException('Khoá file không hợp lệ');
    final results = raw['results'];
    final note = raw['note'];
    final langs = raw['langs'];
    return SubtitleSearch(
      key: key as String,
      results: [if (results is List) ...results.take(150).map(ServerSubtitle.parse).nonNulls],
      note: note is String ? _clip(note, 300) : '',
      languages: langs is String ? _clip(langs, 60) : '',
    );
  }
}

/// `{type:'subs', v:1, key, list:[{id,lang,label,src}], auto}` from the page.
class SubtitleList {
  const SubtitleList({
    required this.key,
    required this.list,
    this.autoId,
    this.preferId,
    this.languages = const [],
    this.translateTarget,
  });

  /// Language the server can translate subtitles into while watching (null = not allowed).
  final String? translateTarget;

  /// Subtitle languages configured on the server (search defaults), e.g. vi, en.
  final List<String> languages;
  final String key;
  final List<ServerSubtitle> list;

  /// What the web player would turn on (saved choice or upload).
  final String? autoId;

  /// Addon subtitle in the preferred language, used when the file has no
  /// embedded subtitle in that language.
  final String? preferId;

  ServerSubtitle? byId(String? id) => id == null ? null : list.where((s) => s.id == id).firstOrNull;

  static SubtitleList parse(Map raw) {
    final key = raw['key'];
    if (!isValidKey(key)) throw const FormatException('Khoá file không hợp lệ');
    final rawList = raw['list'];
    final list = [if (rawList is List) ...rawList.take(200).map(ServerSubtitle.parse).nonNulls];
    final langs = raw['langs'];
    final auto = raw['auto'];
    final prefer = raw['prefer'];
    final tr = raw['translate'];
    return SubtitleList(
      translateTarget: tr is String && tr.isNotEmpty && tr.length <= 16 ? tr : null,
      key: key as String,
      list: list,
      autoId: auto is String && auto.isNotEmpty ? auto : null,
      preferId: prefer is String && prefer.isNotEmpty ? prefer : null,
      languages: [
        if (langs is List)
          for (final l in langs.take(20))
            if (l is String && l.isNotEmpty && l.length <= 8) l,
      ],
    );
  }
}

/// `{type:'subTr', v:1, key, id, req, total, done, ready_until_ms, running, provider, target, error, srt}`:
/// progress of a live subtitle translation (`/api/subs/translate`); `srt` only when new lines were translated.
class SubtitleTranslation {
  const SubtitleTranslation({
    required this.key,
    required this.id,
    required this.req,
    required this.total,
    required this.done,
    required this.readyUntil,
    required this.running,
    required this.provider,
    required this.error,
    this.srt,
    this.saved,
  });

  /// Id of the subtitle the server saved once everything was translated (`up:N`).
  final String? saved;
  final String key;
  final String id;
  final int req;
  final int total;
  final int done;
  final Duration readyUntil;
  final bool running;
  final String provider;
  final String error;
  final String? srt;

  static SubtitleTranslation parse(Map raw) {
    final key = raw['key'];
    if (!isValidKey(key)) throw const FormatException('Khoá file không hợp lệ');
    int n(Object? v) => v is num && v.isFinite ? v.toInt() : 0;
    final srt = raw['srt'];
    final err = raw['error'];
    final id = raw['id'];
    final prov = raw['provider'];
    return SubtitleTranslation(
      key: key as String,
      id: id is String ? _clip(id, 300) : '',
      req: n(raw['req']),
      total: n(raw['total']),
      done: n(raw['done']),
      readyUntil: Duration(milliseconds: n(raw['ready_until_ms'])),
      running: raw['running'] == true,
      provider: prov is String ? _clip(prov, 80) : '',
      error: err is String ? _clip(err, 300) : '',
      srt: srt is String && srt.isNotEmpty && srt.length <= 16 * 1024 * 1024 ? srt : null,
      saved: raw['saved'] is String && (raw['saved'] as String).startsWith('up:') ? _clip(raw['saved'] as String, 40) : null,
    );
  }
}

/// `{type:'subSync', v:1, key, id, req, state, step, error, method, note, scale, offset_ms, confident}`:
/// automatic subtitle timing (`/api/subs/sync`). When done the subtitle needs t' = scale·t + offset.
class SubtitleSync {
  const SubtitleSync({
    required this.key,
    required this.id,
    required this.req,
    required this.state,
    this.step = '',
    this.error = '',
    this.method = '',
    this.note = '',
    this.scale = 1,
    this.offset = Duration.zero,
    this.confident = false,
  });
  final String key;
  final String id;
  final int req;

  /// running | done | error
  final String state;
  final String step;
  final String error;

  /// reference (subtitle shipped with the release) | audio
  final String method;
  final String note;
  final double scale;
  final Duration offset;
  final bool confident;

  static SubtitleSync parse(Map raw) {
    final key = raw['key'];
    if (!isValidKey(key)) throw const FormatException('Khoá file không hợp lệ');
    String str(String k, int max) => raw[k] is String ? _clip(raw[k] as String, max) : '';
    final scale = raw['scale'];
    final off = raw['offset_ms'];
    final state = str('state', 16);
    final s = scale is num && scale.isFinite && scale > 0.5 && scale < 2 ? scale.toDouble() : 1.0;
    final o = off is num && off.isFinite && off.abs() < 600000 ? off.toInt() : 0;
    return SubtitleSync(
      key: key as String,
      id: str('id', 300),
      req: raw['req'] is num ? (raw['req'] as num).toInt() : 0,
      state: const {'running', 'done', 'error'}.contains(state) ? state : 'error',
      step: str('step', 200),
      error: str('error', 300),
      method: str('method', 20),
      note: str('note', 200),
      scale: s,
      offset: Duration(milliseconds: o),
      confident: raw['confident'] == true,
    );
  }
}

/// `{type:'subText', v:1, key, id, lang, label, format, text}`: subtitle
/// content fetched by the page with its own session (`/api/subs/get`).
class SubtitleText {
  const SubtitleText({required this.key, required this.id, required this.label, required this.text, this.language});
  final String key;
  final String id;
  final String label;
  final String text;
  final String? language;

  static const _formats = {'srt', 'ass', 'ssa', 'vtt', 'webvtt', 'sub'};

  static SubtitleText parse(Map raw) {
    final key = raw['key'];
    final id = raw['id'];
    final text = raw['text'];
    final format = raw['format'];
    if (!isValidKey(key)) throw const FormatException('Khoá file không hợp lệ');
    if (id is! String || id.isEmpty) throw const FormatException('Phụ đề không hợp lệ');
    if (text is! String || text.isEmpty || text.length > 8 * 1024 * 1024) {
      throw const FormatException('Phụ đề rỗng hoặc quá lớn');
    }
    if (format is String && format.isNotEmpty && !_formats.contains(format.toLowerCase())) {
      throw const FormatException('Định dạng phụ đề không hỗ trợ');
    }
    final label = raw['label'];
    final lang = raw['lang'];
    return SubtitleText(
      key: key as String,
      id: id,
      label: label is String && label.isNotEmpty ? _clip(label, 80) : 'Phụ đề',
      text: text,
      language: lang is String && lang.isNotEmpty ? _clip(lang, 16) : null,
    );
  }
}

/// One other version / source of the file being played (`{type:'alts'}` from the page).
class AltOption {
  const AltOption({required this.label, this.url, this.token, this.cached = true, this.library = false});
  final String label;

  /// Library version: played directly (`/s/<key>`).
  final Uri? url;

  /// Addon stream: the page turns it into a link (`/api/sources/select`).
  final String? token;
  final bool cached;
  final bool library;

  static AltOption? parse(Object? raw, {required bool library}) {
    if (raw is! Map) return null;
    final label = raw['label'];
    if (label is! String || label.isEmpty) return null;
    final url = raw['url'] is String ? Uri.tryParse(raw['url'] as String) : null;
    final token = raw['token'] is String ? raw['token'] as String : null;
    if (library && (url == null || !(url.isScheme('http') || url.isScheme('https')))) return null;
    if (!library && (token == null || token.isEmpty || token.length > 4000)) return null;
    return AltOption(label: _clip(label, 200), url: url, token: token, cached: raw['cached'] != false, library: library);
  }
}

/// `{type:'alts', v:1, key, library:[{label,url}], streams:[{label,token,cached}], message}`.
class Alternatives {
  const Alternatives({required this.key, this.library = const [], this.streams = const [], this.message = ''});
  final String key;
  final List<AltOption> library;
  final List<AltOption> streams;
  final String message;

  static Alternatives parse(Map raw) {
    final key = raw['key'];
    if (!isValidKey(key)) throw const FormatException('Khoá file không hợp lệ');
    List<AltOption> list(Object? v, bool lib) =>
        [if (v is List) ...v.take(40).map((x) => AltOption.parse(x, library: lib)).nonNulls];
    final m = raw['message'];
    return Alternatives(
      key: key as String,
      library: list(raw['library'], true),
      streams: list(raw['streams'], false),
      message: m is String ? _clip(m, 300) : '',
    );
  }
}

/// `{type:'altUrl', v:1, key, url, label, error, token, confirm}`: the link for an addon stream the player picked.
class AltUrl {
  const AltUrl({required this.key, this.url, this.label = '', this.error = '', this.token, this.confirm = false});
  final String key;
  final Uri? url;
  final String label;
  final String error;

  /// The option this answers ([AltOption.token]); null from an older page.
  final String? token;

  /// Not in the cache: the viewer has to agree first ([error] says to what), then it is asked for again with
  /// `confirm: true`.
  final bool confirm;

  static AltUrl parse(Map raw) {
    final key = raw['key'];
    if (!isValidKey(key)) throw const FormatException('Khoá file không hợp lệ');
    final u = raw['url'] is String ? Uri.tryParse(raw['url'] as String) : null;
    final ok = u != null && (u.isScheme('http') || u.isScheme('https'));
    return AltUrl(
      key: key as String,
      url: ok ? u : null,
      label: raw['label'] is String ? _clip(raw['label'] as String, 200) : '',
      error: raw['error'] is String ? _clip(raw['error'] as String, 300) : (ok ? '' : 'Không nhận được link'),
      token: raw['token'] is String ? raw['token'] as String : null,
      confirm: !ok && raw['confirm'] == true,
    );
  }
}
