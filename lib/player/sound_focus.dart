import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';

import '../util/log.dart';

/// Sound shared with the other apps of a phone or tablet while mpv plays (SoundFocus.kt, AppDelegate.swift): a call or
/// another player pauses the film, headphones pulled out too, and after a call it goes on. mpv itself knows none of
/// this; Media3 does it alone.
class SoundFocus {
  SoundFocus(this._player) {
    _channel.setMethodCallHandler((call) => onEvent(call.method));
    _playing = _player.stream.playing.listen(_onPlaying);
    if (_player.state.playing) _onPlaying(true);
  }

  static bool get needed => Platform.isAndroid || Platform.isIOS;
  static const _channel = MethodChannel('torboxstrm/sound');

  final Player _player;
  late final StreamSubscription<bool> _playing;
  bool _closed = false;

  /// Paused by a call: goes on when it is over, unless the viewer did something else meanwhile.
  bool _waiting = false;

  Future<void> _onPlaying(bool playing) async {
    if (playing) {
      _waiting = false;
      final got = await _call('take');
      // a call is going on
      if (got == false && !_closed && _player.state.playing) await _player.pause();
    } else if (!_waiting) {
      await _call('give');
    }
  }

  Future<void> onEvent(String event) async {
    if (_closed) return;
    switch (event) {
      case 'interrupted':
        if (!_player.state.playing) return;
        _waiting = true;
        await _player.pause();
      case 'back':
        if (!_waiting) return;
        _waiting = false;
        await _player.play();
      case 'lost' || 'noisy':
        // for good: another film or song is on, or the sound would come out of the speaker
        _waiting = false;
        if (_player.state.playing) await _player.pause();
    }
    appLog('sound: $event');
  }

  Future<Object?> _call(String method) async {
    try {
      return await _channel.invokeMethod<Object?>(method);
    } catch (e) {
      appLog('sound: $method: $e');
      return null;
    }
  }

  void close() {
    if (_closed) return;
    _closed = true;
    unawaited(_playing.cancel());
    unawaited(_call('give'));
  }
}
