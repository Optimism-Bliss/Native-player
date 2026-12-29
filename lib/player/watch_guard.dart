import 'dart:async';

import 'package:flutter/foundation.dart';

import 'player_settings.dart';

/// Why playback was stopped for the viewer.
enum GuardStop { sleepTimer, episodeEnd, idle }

/// Sleep timer and "still watching?". One for the app: a sleep timer goes on over the change to another film.
class WatchGuard {
  WatchGuard({DateTime Function()? now}) : _now = now ?? DateTime.now {
    _lastTouch = _now();
  }

  static final WatchGuard instance = WatchGuard();

  final DateTime Function() _now;
  late DateTime _lastTouch;
  Timer? _timer, _warning;

  /// When the film stops; null = no timer.
  final ValueNotifier<DateTime?> sleepAt = ValueNotifier(null);

  /// Stop when the current episode ends.
  final ValueNotifier<bool> sleepAtEnd = ValueNotifier(false);

  /// Set while the film is stopped and the viewer has not answered yet.
  final ValueNotifier<GuardStop?> stopped = ValueNotifier(null);

  Future<void> Function()? _pause;
  void Function(String)? _say;

  void attach({required Future<void> Function() pause, required void Function(String) say}) {
    _pause = pause;
    _say = say;
    stopped.value = null;
    touch();
  }

  /// [pause] tells which player leaves: the next one may already be there.
  void detach(Future<void> Function() pause) {
    if (_pause != pause) return;
    _pause = null;
    _say = null;
    stopped.value = null;
  }

  /// The viewer did something.
  void touch() => _lastTouch = _now();

  void sleepIn(Duration? after) {
    _timer?.cancel();
    _warning?.cancel();
    sleepAtEnd.value = false;
    sleepAt.value = after == null ? null : _now().add(after);
    if (after == null) return;
    _timer = Timer(after, _sleep);
    const minute = Duration(minutes: 1);
    if (after > minute) _warning = Timer(after - minute, () => _say?.call('Còn 1 phút nữa là dừng phim'));
  }

  void sleepAfterEpisode() {
    sleepIn(null);
    sleepAtEnd.value = true;
  }

  void _sleep() {
    sleepAt.value = null;
    final pause = _pause;
    if (pause == null) return; // no film on
    stopped.value = GuardStop.sleepTimer;
    unawaited(pause());
  }

  bool get _idle {
    final hours = PlayerSettings.askAfterHours;
    return hours > 0 && _now().difference(_lastTouch) >= Duration(hours: hours);
  }

  /// Whether the next episode has to wait for the viewer.
  bool get holds => sleepAtEnd.value || _idle;

  /// A film or episode ended, [more]: another one would start by itself. True when that has to wait.
  bool holdNext({required bool more}) {
    if (!more) sleepAtEnd.value = false; // it ended as asked; the timer is not for the next film
    if (!more || !holds) return false;
    stopped.value = sleepAtEnd.value ? GuardStop.episodeEnd : GuardStop.idle;
    sleepAtEnd.value = false;
    return true;
  }

  /// The viewer goes on.
  void resume() {
    stopped.value = null;
    touch();
  }
}
