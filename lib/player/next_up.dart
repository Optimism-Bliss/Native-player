import 'dart:async';

import '../bridge.dart';
import '../util/log.dart';
import 'film_links.dart';
import 'hdr/hdr_service.dart';
import 'player_host.dart';
import 'watch_guard.dart';

/// Gets the next episode ready while the current one ends, so that it starts sooner: the server looks up its link on
/// the cloud (kept there for half an hour, and time to find another source when that one is gone), its header is read
/// for HDR / Dolby Vision, and its subtitles are collected. Of the film itself only mpv reads a few seconds ([NextInMpv]).
class NextUp {
  NextUp({required this.subtitles, Future<bool> Function(String probeKey, Uri url)? warm}) : _warm = warm ?? _fetch;

  /// Asks the page for the subtitles of a file.
  final void Function(String key) subtitles;
  final Future<bool> Function(String probeKey, Uri url) _warm;

  /// Time to the end, as watched, from which on the next episode is prepared: before most endings start, and close
  /// enough for the link not to be too old when it is needed.
  static const ahead = Duration(minutes: 3);

  String? _key;
  int _tries = 0;
  bool _busy = false;

  /// Told now and then while a file plays. [probeKey] is the one [HdrService] is asked with when [next] is opened.
  void onProgress({
    required Duration left,
    required double rate,
    required QueueItem? next,
    required Uri url,
    required String probeKey,
  }) {
    if (next == null || left <= Duration.zero || left > ahead * (rate <= 0 ? 1 : rate)) return;
    // Only files of the library: asking an addon for a source may start a download there.
    if (!(url.isScheme('http') || url.isScheme('https')) || !url.path.contains('/s/')) return;
    if (WatchGuard.instance.sleepAtEnd.value) return; // the viewer stops after this one
    if (next.key != _key) {
      _key = next.key;
      _tries = 0;
      subtitles(next.key);
    }
    if (_busy || _tries >= 2) return;
    unawaited(_prepare(next, url, probeKey));
  }

  Future<void> _prepare(QueueItem next, Uri url, String probeKey) async {
    _busy = true;
    _tries++;
    final watch = Stopwatch()..start();
    var ok = false;
    try {
      ok = await _warm(probeKey, url);
    } catch (e) {
      appLog('next: $e');
    }
    _busy = false;
    if (ok && next.key == _key) _tries = 2;
    appLog('next: "${next.title}" ${ok ? 'ready' : 'not reachable'} after ${watch.elapsedMilliseconds} ms');
  }

  /// A look-up may take the server a while (a file fetched again); nobody waits for it here.
  static const _budget = Duration(seconds: 40);

  static Future<bool> _fetch(String probeKey, Uri url) async {
    if (HdrService.enabled) return HdrService.warm(probeKey, url, budget: _budget);
    return (await FilmLinks.instance.source(url, guess: true).timeout(_budget)).status < 400;
  }
}

/// Towards the end, once mpv has all of this episode, it opens the next one behind it and reads the first seconds of it
/// (`prefetch-playlist`). Opened under the same address later on, that one is there at once; whatever else is opened
/// instead, mpv lets it go.
class NextInMpv {
  NextInMpv({required this.prop, required this.setAll, required this.command});

  final Future<String> Function(String name) prop;
  final Future<void> Function(Map<String, String> values) setAll;
  final Future<void> Function(List<String> args) command;

  /// From here on to the end, in time as watched.
  static const ahead = Duration(minutes: 2);

  /// Seconds of it: enough to begin with, and not much fetched for nothing when the viewer leaves at the end.
  static const beginning = '10';

  bool _open = false, _busy = false;
  bool get isOpen => _open;

  /// Told with every step of a film of [length] that has [left] to go, as watched. [address]: what the next episode
  /// will be opened as, null when there is none to open. [stale]: another film is on by now.
  Future<void> onPosition({
    required Duration left,
    required Duration length,
    required Future<String> Function()? address,
    required bool Function() stale,
  }) async {
    if (_open) {
      // gone back to an earlier scene: this film is the one to read ahead again, and nothing may follow it by itself
      if (left > ahead + const Duration(seconds: 30)) await Future.wait([command(['playlist-clear']), release()]);
      return;
    }
    if (address == null || _busy || left > ahead || left <= Duration.zero) return;
    _busy = true;
    try {
      final cached = double.tryParse(await prop('demuxer-cache-time')) ?? 0;
      if (stale() || length - Duration(seconds: cached.round()) > const Duration(seconds: 3)) return;
      if (await prop('demuxer-cache-idle') != 'yes' || stale()) return;
      final next = await address();
      if (stale()) return;
      _open = true;
      // keep-open: what comes at the end is decided by the app
      await setAll({
        'keep-open': 'always',
        'cache-secs': beginning,
        'demuxer-readahead-secs': beginning,
        'stream-lavf-o': PlayerHost.connections(),
        'prefetch-playlist': 'yes',
      });
      if (!stale()) await command(['loadfile', next, 'append']);
      appLog('next: opened behind this one');
    } catch (e) {
      appLog('next: $e');
    } finally {
      // not yet: looked at again in a moment, not with every picture
      Timer(const Duration(seconds: 2), () => _busy = false);
    }
  }

  /// The film is over or left: mpv reads the next one as any other.
  Future<void> release() async {
    if (!_open) return;
    _open = false;
    await setAll({'keep-open': 'yes', ...PlayerHost.readAhead, 'prefetch-playlist': 'no'});
  }

  /// Nothing is opened after this film: mpv would keep what it has, and the connection, until something is.
  Future<void> drop() async {
    if (!_open) return;
    await command(['loadfile', 'memory://', 'replace']);
    await release();
  }
}
