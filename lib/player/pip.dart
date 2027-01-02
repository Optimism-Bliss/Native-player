import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';

import '../util/log.dart';
import '../util/tv_mode.dart';
import 'mpv_library.dart';

/// Phones and tablets: picture-in-picture while a film plays (leaving the app shrinks the video into a small window,
/// like most video apps). Android shrinks the app itself (MainActivity.kt); iPhone / iPad (iOS 15+) show the film's
/// pictures in a window of the system, while the app is in the background (media_kit_video, pip/PictureInPicture.swift).
class Pip {
  static const _channel = MethodChannel('torboxstrm/pip');

  static bool _iosSupported = false;

  /// iOS: not with the GPU Next renderer, whose pictures never leave the GPU.
  static bool get available =>
      Platform.isIOS ? _iosSupported && (!MpvLibrary.next || MpvLibrary.direct) : Platform.isAndroid && !isTvDevice;

  /// iOS says whether this device has it. Call once when the app starts, after the player settings are loaded.
  static Future<void> prepare() async {
    if (!Platform.isIOS) return;
    try {
      _iosSupported = await _channel.invokeMethod<bool>('supported') ?? false;
    } catch (e) {
      appLog('pip: $e');
    }
  }

  /// True while the film is shown in the small window.
  static final ValueNotifier<bool> active = ValueNotifier(false);

  /// Called when the user closes the small window (playback should stop).
  static VoidCallback? onDismissed;

  /// Android: the screen went off with the film in the small window. Android 12 stops the app only seconds later.
  static VoidCallback? onScreenOff;

  /// iOS: skip buttons of the small window.
  static ValueChanged<Duration>? onSkip;
  static bool _handler = false;

  static void _listen() {
    if (_handler) return;
    _handler = true;
    _channel.setMethodCallHandler(handleCall);
  }

  @visibleForTesting
  static Future<void> handleCall(MethodCall call) async {
    final a = call.arguments;
    if (a is! Map) return;
    switch (call.method) {
      case 'pip':
        active.value = a['on'] == true;
        if (a['dismissed'] == true) onDismissed?.call();
      case 'screenOff':
        onScreenOff?.call();
      case 'play': // iOS: the window's own button
        await (a['on'] == true ? _player?.play() : _player?.pause());
      case 'skip':
        final s = a['seconds'];
        if (s is num) onSkip?.call(Duration(milliseconds: (s * 1000).round()));
    }
  }

  static ({bool on, int width, int height})? _wanted;
  static int _held = 0;

  /// While [action] shows a screen of the system over the player (the file picker): Android would take that for leaving
  /// the app and shrink the film.
  static Future<T> hold<T>(Future<T> Function() action) async {
    if (!available) return action();
    final armed = _wanted?.on ?? false;
    _held++;
    if (armed) await _arm(false);
    try {
      return await action();
    } finally {
      _held--;
      final w = _wanted;
      if (_held == 0 && w != null && w.on) await _arm(true, width: w.width, height: w.height);
    }
  }

  /// Playing: allow the small window, with the video's shape.
  static Future<void> arm(bool on, {int width = 16, int height = 9}) async {
    _wanted = (on: on, width: width, height: height);
    if (_held == 0) await _arm(on, width: width, height: height);
  }

  /// iOS: the film is shown another way from now on, which decides whether it can go into the small window.
  static Future<void> refresh() async {
    final w = _wanted;
    if (_held == 0 && w != null && w.on) await _arm(true, width: w.width, height: w.height);
  }

  static Future<void> _arm(bool on, {int width = 16, int height = 9}) async {
    if (!available) return;
    _listen();
    try {
      final handle = Platform.isIOS ? await _player?.handle : null;
      await _channel.invokeMethod<bool>('arm', {'on': on, 'w': width, 'h': height, 'handle': ?handle});
    } catch (_) {}
  }

  static Player? _player;
  static final List<StreamSubscription<Object?>> _subs = [];
  static Duration _told = Duration.zero;

  /// iOS draws the window's button and progress bar from what it is told: keeps telling it about [player] until
  /// [release]. Android needs none of this.
  static void follow(Player player) {
    if (!Platform.isIOS || !available) return;
    _listen();
    _player = player;
    _subs
      ..add(player.stream.playing.listen((_) => _tell()))
      ..add(player.stream.duration.listen((_) => _tell()))
      ..add(player.stream.rate.listen((_) => _tell()))
      ..add(player.stream.position.listen((p) {
        // the window's clock runs on its own: only now and then, and at once after a jump
        if ((p - _told).abs() >= const Duration(seconds: 5) || p < _told) _tell();
      }));
    _tell();
  }

  static void _tell() {
    final s = _player?.state;
    if (s == null) return;
    _told = s.position;
    _channel.invokeMethod<void>('state', {
      'playing': s.playing,
      'position': s.position.inMilliseconds / 1000,
      'duration': s.duration.inMilliseconds / 1000,
      'rate': s.rate,
    }).catchError((Object _) {});
  }

  /// The player closes: no small window any more.
  static Future<void> release() async {
    _wanted = null;
    onDismissed = null;
    onScreenOff = null;
    onSkip = null;
    for (final s in _subs) {
      unawaited(s.cancel());
    }
    _subs.clear();
    if (!Platform.isIOS) return arm(false);
    if (_player == null) return;
    _player = null;
    active.value = false;
    try {
      await _channel.invokeMethod<void>('release');
    } catch (_) {}
  }

  static Future<bool> enter() async {
    if (!available) return false;
    _listen();
    try {
      return await _channel.invokeMethod<bool>('enter') ?? false;
    } catch (_) {
      return false;
    }
  }
}
