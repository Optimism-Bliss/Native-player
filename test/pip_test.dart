import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:torbox_strm_player/player/pip.dart';

/// What the native side (MainActivity.kt, PictureInPicture.swift) tells the player.
void main() {
  Future<void> call(String method, Map<String, Object?> args) => Pip.handleCall(MethodCall(method, args));

  tearDown(() {
    Pip.onDismissed = null;
    Pip.onSkip = null;
    Pip.active.value = false;
  });

  test('window opens and goes back to the app: playback is left alone', () async {
    var dismissed = 0;
    Pip.onDismissed = () => dismissed++;
    await call('pip', {'on': true, 'dismissed': false});
    expect(Pip.active.value, isTrue);
    await call('pip', {'on': false, 'dismissed': false});
    expect(Pip.active.value, isFalse);
    expect(dismissed, 0);
  });

  test('window closed with its X: playback stops', () async {
    var dismissed = 0;
    Pip.onDismissed = () => dismissed++;
    await call('pip', {'on': true, 'dismissed': false});
    await call('pip', {'on': false, 'dismissed': true});
    expect(dismissed, 1);
  });

  test('skip buttons (iOS), play without a player does nothing', () async {
    final skips = <Duration>[];
    Pip.onSkip = skips.add;
    await call('skip', {'seconds': -15.0});
    await call('skip', {'seconds': 10});
    await call('play', {'on': true});
    expect(skips, const [Duration(seconds: -15), Duration(seconds: 10)]);
  });
}
