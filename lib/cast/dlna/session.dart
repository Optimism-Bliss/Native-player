/// One playback on a DLNA renderer: link (direct, else through the phone's relay), subtitles, start position,
/// state polling, "Xem tiếp" progress to the server.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../util/log.dart';
import '../../player/watch_sync.dart';
import 'avtransport.dart';
import 'device.dart';
import 'relay.dart';

/// A subtitle the TV can be given: text already on the phone (file from the device, the one playing), or a
/// server / addon subtitle fetched through the page when picked.
class DlnaSubtitle {
  const DlnaSubtitle({required this.id, required this.label, this.text});
  final String id;
  final String label;
  final String? text;
}

/// Fetches a server subtitle's text by id (through the page that opened the player); null when it cannot.
typedef DlnaSubtitleFetch = Future<String?> Function(DlnaSubtitle sub);

class DlnaMedia {
  const DlnaMedia({
    required this.key,
    required this.url,
    required this.title,
    this.subtitle,
    this.start = Duration.zero,
    this.mid,
    this.spec,
    this.watch,
    this.poster,
    this.subtitles = const [],
    this.current,
    this.fetch,
  });
  final String key;
  final Uri url;
  final String title;
  final Uri? subtitle;
  final Duration start;
  final String? mid;
  final String? spec;
  final WatchTarget? watch;
  final String? poster;

  /// Subtitles that can be picked on the TV remote, and the one on when the film was handed over.
  final List<DlnaSubtitle> subtitles;
  final DlnaSubtitle? current;
  final DlnaSubtitleFetch? fetch;
}

enum DlnaPath { direct, relay }

class DlnaStatus {
  const DlnaStatus({this.state = '', this.position = Duration.zero, this.duration = Duration.zero, this.path, this.error});
  final String state;
  final Duration position;
  final Duration duration;
  final DlnaPath? path;
  final String? error;
  bool get playing => state == 'PLAYING';

  DlnaStatus copy({String? state, Duration? position, Duration? duration, DlnaPath? path, String? error, bool clearError = false}) =>
      DlnaStatus(
        state: state ?? this.state,
        position: position ?? this.position,
        duration: duration ?? this.duration,
        path: path ?? this.path,
        error: clearError ? null : (error ?? this.error),
      );
}

class DlnaSession {
  DlnaSession(this.renderer, this.media) : av = AvTransport(renderer);

  /// The session still playing on a TV after its remote was left (back button): the player's cast button reopens
  /// its remote instead of starting another one.
  static DlnaSession? active;
  bool get closed => _closed;

  final DlnaRenderer renderer;
  final DlnaMedia media;
  final AvTransport av;
  final status = ValueNotifier(const DlnaStatus());
  DlnaRelay? _relay;
  Timer? _poll;
  WatchSync? _sync;
  bool _closed = false;
  bool _seeked = false;
  late Duration _resume = media.start;

  /// Subtitle showing on the TV now (null = none).
  final subtitle = ValueNotifier<DlnaSubtitle?>(null);
  int _failures = 0;

  /// Tries the server's link directly; when the TV does not start it within [wait] (HTTPS, redirect, headers),
  /// plays it through the phone instead.
  Future<void> start({Duration wait = const Duration(seconds: 10), bool forceRelay = false}) async {
    if (media.watch != null) {
      _sync = WatchSync(media.watch!, client: 'dlna-${renderer.brand}', title: media.title, poster: media.poster)..begin(media.key);
    }
    String? subText;
    final cur = media.current;
    if (cur != null) {
      subText = cur.text ?? await media.fetch?.call(cur);
      if (subText != null) subtitle.value = cur;
    }
    if (subText == null && media.subtitle != null) subText = await _fetchText(media.subtitle!);
    await _castService(true);
    if (!forceRelay) {
      // The server's link answers with a redirect to the CDN, which many TVs do not follow: give the TV the CDN link
      // itself. When the TV plays it, the phone is free (subtitles, if any, are fetched from the phone once at start).
      final cdn = await _resolve(media.url);
      for (final u in {cdn, media.url}) {
        if (u == null) continue;
        if (await _tryPath(DlnaPath.direct, wait, subText: subText, direct: u)) return _run();
      }
      appLog('dlna: ${renderer.name} không phát được link trực tiếp → chuyển qua điện thoại');
    }
    if (!await _tryPath(DlnaPath.relay, wait, subText: subText)) {
      await _castService(false);
      final msg = '${renderer.name} không phát được file này (định dạng / mã hoá TV không hỗ trợ?)';
      status.value = status.value.copy(error: msg);
      throw DlnaError(msg);
    }
    _run();
  }

  /// Where the server's link redirects to (the CDN), asked with a 1-byte range so nothing is downloaded.
  Future<Uri?> _resolve(Uri u) async {
    final c = HttpClient()..connectionTimeout = const Duration(seconds: 8);
    try {
      final rq = await c.getUrl(u);
      rq.headers.set(HttpHeaders.rangeHeader, 'bytes=0-0');
      final res = await rq.close().timeout(const Duration(seconds: 15));
      unawaited(res.listen(null).cancel());
      if (res.statusCode >= 400 || res.redirects.isEmpty) return null;
      var at = u;
      for (final r in res.redirects) {
        at = at.resolveUri(r.location);
      }
      return at == u ? null : at;
    } on Object catch (e) {
      appLog('dlna: không lấy được link CDN: $e');
      return null;
    } finally {
      c.close(force: true);
    }
  }

  /// Android: a foreground service (notification "Đang phát lên TV", Wi-Fi + CPU kept awake) so the screen can turn
  /// off or another app be used while the TV plays — needed by the relay path and for "Xem tiếp" progress.
  bool _service = false;
  Future<void> _castService(bool on) async {
    if (!Platform.isAndroid || on == _service) return;
    _service = on;
    try {
      await const MethodChannel('torboxstrm/intent').invokeMethod('castService', {'on': on, 'title': 'Đang phát lên ${renderer.name}', 'text': media.title});
    } on Object catch (e) {
      appLog('dlna: dịch vụ nền: $e');
    }
  }

  Future<String?> _fetchText(Uri u) async {
    final c = HttpClient()..connectionTimeout = const Duration(seconds: 8);
    try {
      final res = await (await c.getUrl(u)).close().timeout(const Duration(seconds: 15));
      if (res.statusCode != 200) return null;
      return await res.transform(const Utf8Decoder(allowMalformed: true)).join();
    } on Object catch (e) {
      appLog('dlna: không tải được phụ đề: $e');
      return null;
    } finally {
      c.close(force: true);
    }
  }

  Future<bool> _tryPath(DlnaPath path, Duration wait, {String? subText, Uri? direct}) async {
    Uri url = direct ?? media.url;
    Uri? sub;
    // subtitles are always served by the phone (TVs want plain HTTP + SRT); the video only on the relay path
    if (path == DlnaPath.relay || subText != null) {
      final relay = _relay ??= await DlnaRelay.start(renderer.host);
      String? sid;
      if (subText != null) {
        final (id, u) = relay.subtitle(subText);
        sid = id;
        sub = u;
      }
      if (path == DlnaPath.relay) url = relay.video(media.url, subtitleId: sid);
    }
    status.value = status.value.copy(state: 'TRANSITIONING', path: path, clearError: true);
    try {
      try {
        await av.stop();
      } on Object {
        // nothing loaded yet
      }
      await av.setUri(url, buildDidl(title: media.title, url: url, mime: mimeFor(media.url), subtitle: sub));
      await av.play();
    } on Object catch (e) {
      appLog('dlna: ${path.name}: $e');
      return false;
    }
    final until = DateTime.now().add(wait);
    while (DateTime.now().isBefore(until) && !_closed) {
      await Future<void>.delayed(const Duration(milliseconds: 700));
      try {
        final st = await av.state();
        if (st == 'PLAYING') {
          appLog('dlna: ${renderer.name} đang phát (${path.name})');
          return true;
        }
        // some TVs report STOPPED for a moment while loading; give it the full wait unless it errored
      } on Object catch (e) {
        appLog('dlna: trạng thái: $e');
      }
    }
    return false;
  }

  void _run() {
    _poll?.cancel();
    _poll = Timer.periodic(const Duration(seconds: 2), (_) => _tick());
    unawaited(_tick());
  }

  Future<void> _tick() async {
    if (_closed) return;
    try {
      final st = await av.state();
      final p = await av.position();
      _failures = 0;
      final pos = p.position ?? status.value.position;
      final dur = p.duration ?? status.value.duration;
      status.value = status.value.copy(state: st, position: pos, duration: dur, clearError: true);
      // resume point: seek once the TV plays (most reject Seek before)
      if (!_seeked && st == 'PLAYING' && _resume > const Duration(seconds: 5)) {
        _seeked = true;
        try {
          await av.seek(_resume);
        } on Object catch (e) {
          appLog('dlna: tua tới ${_resume.inSeconds}s lỗi: $e');
        }
      } else if (st == 'PLAYING') {
        _seeked = true;
      }
      _sync?.setPlaying(st == 'PLAYING');
      if (dur > Duration.zero && pos > Duration.zero) {
        unawaited(_sync?.report(
          key: media.key,
          mid: media.mid,
          spec: media.spec,
          pos: pos,
          dur: dur,
          state: st == 'PLAYING' ? 'playing' : (st == 'PAUSED_PLAYBACK' ? 'paused' : 'stopped'),
          mode: 'dlna',
        ));
      }
    } on Object catch (e) {
      if (++_failures == 5) status.value = status.value.copy(error: 'Mất kết nối với ${renderer.name}');
      appLog('dlna: hỏi trạng thái lỗi: $e');
    }
  }

  /// Shows another subtitle (or none): TVs only read the subtitle when a link is opened, so the film is reopened on
  /// the TV (through the relay) at the current position.
  Future<void> setSubtitle(DlnaSubtitle? sub) async {
    String? text;
    if (sub != null) {
      text = sub.text ?? await media.fetch?.call(sub);
      if (text == null) throw DlnaError('Không tải được phụ đề "${sub.label}"');
    }
    final pos = status.value.position;
    _poll?.cancel();
    _resume = pos;
    _seeked = false;
    final ok = await _tryPath(DlnaPath.relay, const Duration(seconds: 15), subText: text);
    _run();
    if (!ok) throw DlnaError('${renderer.name} không mở lại được phim với phụ đề mới');
    subtitle.value = sub;
  }

  bool get hasVolume => av.hasVolume;
  Future<int?> volume() => av.volume();
  Future<void> setVolume(int v) => av.setVolume(v);
  Future<bool?> muted() => av.muted();
  Future<void> setMute(bool on) => av.setMute(on);

  Future<void> togglePause() async {
    if (status.value.playing) {
      await av.pause();
    } else {
      await av.play();
    }
    await _tick();
  }

  Future<void> seekTo(Duration d) async {
    await av.seek(d < Duration.zero ? Duration.zero : d);
    await _tick();
  }

  Future<void> close({bool stopTv = true}) async {
    if (_closed) return;
    _closed = true;
    if (active == this) active = null;
    _poll?.cancel();
    final s = status.value;
    if (_sync != null && s.duration > Duration.zero) {
      await _sync!.report(key: media.key, mid: media.mid, spec: media.spec, pos: s.position, dur: s.duration, state: 'stopped', mode: 'dlna');
    }
    if (stopTv) {
      try {
        await av.stop();
      } on Object {
        // TV gone
      }
    }
    av.close();
    await _relay?.close();
    await _castService(false);
  }

  /// The relay needs this app running; the direct path does not.
  bool get needsPhone => status.value.path == DlnaPath.relay;
}
