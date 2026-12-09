/// One playback on a DLNA renderer: link (direct, else through the phone's relay), subtitles, start position,
/// state polling, "Xem tiếp" progress to the server.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../../util/log.dart';
import '../../player/watch_sync.dart';
import 'avtransport.dart';
import 'device.dart';
import 'relay.dart';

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

  final DlnaRenderer renderer;
  final DlnaMedia media;
  final AvTransport av;
  final status = ValueNotifier(const DlnaStatus());
  DlnaRelay? _relay;
  Timer? _poll;
  WatchSync? _sync;
  bool _closed = false;
  bool _seeked = false;
  int _failures = 0;

  /// Tries the server's link directly; when the TV does not start it within [wait] (HTTPS, redirect, headers),
  /// plays it through the phone instead.
  Future<void> start({Duration wait = const Duration(seconds: 10), bool forceRelay = false}) async {
    if (media.watch != null) {
      _sync = WatchSync(media.watch!, client: 'dlna-${renderer.brand}', title: media.title, poster: media.poster)..begin(media.key);
    }
    String? subText;
    if (media.subtitle != null) subText = await _fetchText(media.subtitle!);
    if (!forceRelay && subText == null) {
      if (await _tryPath(DlnaPath.direct, wait)) return _run();
      appLog('dlna: ${renderer.name} không phát được link trực tiếp → chuyển qua điện thoại');
    }
    // subtitles always go through the relay (TVs want plain HTTP + SRT)
    if (!await _tryPath(DlnaPath.relay, wait, subText: subText)) {
      final msg = '${renderer.name} không phát được file này (định dạng / mã hoá TV không hỗ trợ?)';
      status.value = status.value.copy(error: msg);
      throw DlnaError(msg);
    }
    _run();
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

  Future<bool> _tryPath(DlnaPath path, Duration wait, {String? subText}) async {
    Uri url = media.url;
    Uri? sub;
    if (path == DlnaPath.relay) {
      final relay = _relay ??= await DlnaRelay.start(renderer.host);
      String? sid;
      if (subText != null) {
        final (id, u) = relay.subtitle(subText);
        sid = id;
        sub = u;
      }
      url = relay.video(media.url, subtitleId: sid);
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
      if (!_seeked && st == 'PLAYING' && media.start > const Duration(seconds: 5)) {
        _seeked = true;
        try {
          await av.seek(media.start);
        } on Object catch (e) {
          appLog('dlna: tua tới ${media.start.inSeconds}s lỗi: $e');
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
  }

  /// The relay needs this app running; the direct path does not.
  bool get needsPhone => status.value.path == DlnaPath.relay;
}
