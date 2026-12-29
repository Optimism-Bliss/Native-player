import 'dart:async';

import '../bridge.dart';
import '../util/log.dart';
import 'hdr/dovi_probe.dart';
import 'hdr/hdr_service.dart';
import 'watch_guard.dart';

/// Gets the next episode ready while the current one ends, so that it starts sooner: the server looks up its link on
/// the cloud (kept there for half an hour, and time to find another source when that one is gone), its header is read
/// for HDR / Dolby Vision, and its subtitles are collected. The film itself is not downloaded ahead.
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
    final src = HttpRangeSource(url, timeout: _budget);
    try {
      return (await src.read(0, 1 << 16))?.isNotEmpty ?? false;
    } finally {
      src.close();
    }
  }
}
