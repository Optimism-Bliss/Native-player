/// One playback on a DLNA renderer: link (direct, else through the phone's relay), subtitles, start position,
/// state polling, "Xem tiếp" progress to the server.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../../util/app_channel.dart';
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

  /// Where the film is to go on from, until the TV has got there. What the TV says before that is the start of the
  /// film: it must not take the place of the position kept for "Xem tiếp".
  late Duration? _goTo = _worthSeeking(media.start);
  DateTime? _sought;

  static Duration? _worthSeeking(Duration d) => d > const Duration(seconds: 5) ? d : null;

  /// Subtitle showing on the TV now (null = none).
  final subtitle = ValueNotifier<DlnaSubtitle?>(null);
  int _failures = 0;

  /// When the TV was first seen stopped after it had played.
  DateTime? _stopped;
  bool _played = false;
  bool _asking = false;
  String? _toldState;
  DateTime? _told;

  /// A TV that stays stopped this long is done with the film (it ended, or somebody closed it with the TV's own
  /// remote); less than that happens while it opens a link.
  @visibleForTesting
  static Duration over = const Duration(seconds: 20);
  static const _reportEvery = Duration(seconds: 15);

  @visibleForTesting
  static Duration pollEvery = const Duration(seconds: 2);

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
      await appChannel.invokeMethod('castService', {'on': on, 'title': 'Đang phát lên ${renderer.name}', 'text': media.title});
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
    if (_closed) return;
    _poll?.cancel();
    _poll = Timer.periodic(pollEvery, (_) => _tick());
    unawaited(_tick());
  }

  Future<void> _tick() async {
    if (_closed || _asking) return;
    _asking = true;
    try {
      final st = await av.state();
      final p = await av.position();
      if (_closed) return;
      _failures = 0;
      final now = DateTime.now();
      final playing = st == 'PLAYING';
      final was = status.value;
      final dur = (p.duration ?? Duration.zero) > Duration.zero ? p.duration! : was.duration;
      // a TV that stopped, or opens a link, says 0:00
      var pos = playing || st == 'PAUSED_PLAYBACK' ? p.position ?? was.position : was.position;
      final goTo = _goTo;
      if (goTo != null) {
        final sought = _sought;
        if (sought == null) {
          // most TVs refuse to seek before they play
          if (playing) {
            _sought = now;
            try {
              await av.seek(goTo);
            } on Object catch (e) {
              appLog('dlna: tua tới ${goTo.inSeconds}s lỗi: $e');
            }
          }
          pos = goTo;
        } else if ((pos - goTo).abs() < const Duration(seconds: 30) || now.difference(sought) > const Duration(seconds: 15)) {
          _goTo = null; // there, or it does not want to
        } else {
          pos = goTo;
        }
      }
      if (_closed) return;
      status.value = was.copy(state: st, position: pos, duration: dur, clearError: true);
      _sync?.setPlaying(playing);
      _report(playing ? 'playing' : (st == 'PAUSED_PLAYBACK' ? 'paused' : 'stopped'));
      if (playing) _played = true;
      if (_played && (st == 'STOPPED' || st == 'NO_MEDIA_PRESENT')) {
        if (now.difference(_stopped ??= now) >= over) {
          appLog('dlna: ${renderer.name} đã dừng phát');
          unawaited(close(stopTv: false));
        }
      } else {
        _stopped = null;
      }
    } on Object catch (e) {
      if (_closed) return;
      if (++_failures == 5) status.value = status.value.copy(error: 'Mất kết nối với ${renderer.name}');
      appLog('dlna: hỏi trạng thái lỗi: $e');
    } finally {
      _asking = false;
    }
  }

  /// Tells the server when something changed, else every [_reportEvery].
  void _report(String state) {
    final s = status.value, now = DateTime.now();
    if (_sync == null || s.duration <= Duration.zero || s.position <= Duration.zero) return;
    if (state == _toldState && _told != null && now.difference(_told!) < _reportEvery) return;
    _toldState = state;
    _told = now;
    unawaited(_send(state));
  }

  Future<void> _send(String state) async {
    final s = status.value;
    await _sync?.report(
      key: media.key,
      mid: media.mid,
      spec: media.spec,
      pos: s.position,
      dur: s.duration,
      state: state,
      mode: 'dlna',
    );
  }

  /// Shows another subtitle (or none): TVs only read the subtitle when a link is opened, so the film is reopened on
  /// the TV (through the relay) at the current position.
  Future<void> setSubtitle(DlnaSubtitle? sub) async {
    String? text;
    if (sub != null) {
      text = sub.text ?? await media.fetch?.call(sub);
      if (text == null) throw DlnaError('Không tải được phụ đề "${sub.label}"');
    }
    _poll?.cancel();
    _goTo = _worthSeeking(status.value.position);
    _sought = null;
    _stopped = null;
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
    final to = d < Duration.zero ? Duration.zero : d;
    await av.seek(to);
    // the TV takes a moment to get there, and says the old place meanwhile
    _goTo = to;
    _sought = DateTime.now();
    status.value = status.value.copy(position: to);
    await _tick();
  }

  Future<void> close({bool stopTv = true}) async {
    if (_closed) return;
    _closed = true;
    if (active == this) active = null;
    _poll?.cancel();
    _sync?.setPlaying(false);
    final s = status.value;
    final told = s.duration > Duration.zero && s.position > Duration.zero ? _send('stopped') : Future<void>.value();
    status.value = s.copy(state: 'STOPPED');
    if (stopTv) {
      try {
        await av.stop();
      } on Object {
        // TV gone
      }
    }
    av.close();
    await _relay?.close();
    await told;
    await _castService(false);
  }

  /// The relay needs this app running; the direct path does not.
  bool get needsPhone => status.value.path == DlnaPath.relay;
}
