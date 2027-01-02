import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:window_manager/window_manager.dart';

import 'win_windows.dart';

/// Completes once main() has shown and focused the desktop window; hiding it
/// earlier is undone by that first show.
final Completer<void> appWindowShown = Completer<void>();

bool get isDesktop => Platform.isWindows || Platform.isLinux || Platform.isMacOS;

/// Fullscreen for desktop windows; immersive landscape on Android.
class FullscreenHelper {
  static final ValueNotifier<bool> isFullscreen = ValueNotifier(false);

  /// Windows web window mode: the player is full screen over the web window,
  /// so Esc leaves the player instead of shrinking it to a small window.
  static bool escapeClosesPlayer = false;

  static Future<void> set(bool value) async {
    if (Platform.isWindows && WebWindowNative.setFullScreen(value)) {
      // own Win32 full screen: window_manager kept the title bar of the (maximized) app window
    } else if (isDesktop) {
      await windowManager.setFullScreen(value);
    } else if (value) {
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    } else {
      // Android 9 and older do not know edgeToEdge: without this the bars would stay away after a film
      if (Platform.isAndroid) await SystemChrome.setEnabledSystemUIMode(SystemUiMode.manual, overlays: SystemUiOverlay.values);
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    }
    isFullscreen.value = value;
  }

  static Future<void> toggle() => set(!isFullscreen.value);

  /// [set] on a desktop, and until the window has drawn two frames at its new size, a quarter of a second at most: a
  /// film's texture must not be in it while the size changes.
  static Future<void> resize(bool value) async {
    final binding = WidgetsBinding.instance;
    Size? size() => binding.platformDispatcher.implicitView?.physicalSize;
    final was = size();
    await set(value);
    var at = was, drawn = 0, late = false;
    final limit = Timer(const Duration(milliseconds: 250), () => late = true);
    while (drawn < 2 && !late) {
      // a window that is not on the screen draws nothing
      await binding.endOfFrame.timeout(const Duration(milliseconds: 100), onTimeout: () {});
      drawn = size() == at && at != was ? drawn + 1 : 0;
      at = size();
    }
    limit.cancel();
  }

  /// Phone player held upright (short vertical dramas). Landscape is the
  /// default: every time the player opens it starts in landscape again.
  static final ValueNotifier<bool> portrait = ValueNotifier(false);

  static const _landscape = [DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight];

  /// Player on a phone / tablet: switch between landscape (default) and portrait.
  static Future<void> setPortrait(bool value) async {
    if (isDesktop) return;
    portrait.value = value;
    await SystemChrome.setPreferredOrientations(value ? const [DeviceOrientation.portraitUp] : _landscape);
  }

  /// Called when the player opens: phones go immersive + landscape.
  static Future<void> enterPlayer() async {
    if (isDesktop) return;
    portrait.value = false;
    await SystemChrome.setPreferredOrientations(_landscape);
    await set(true);
  }

  static Future<void> exitPlayer() async {
    if (isDesktop) {
      if (isFullscreen.value) await set(false);
      return;
    }
    portrait.value = false;
    await SystemChrome.setPreferredOrientations([]);
    await set(false);
  }
}
