import 'dart:async';
import 'dart:io';

import 'package:window_manager/window_manager.dart';

import '../download/downloads.dart';
import '../player/playback_controller.dart';
import 'log.dart';

/// Desktop quit that cannot hang: the film's place is saved and libmpv stopped (each with a time limit), then the
/// process ends, so that no stream goes on downloading in the background. The window's own close button takes the same
/// way: letting Windows destroy the window under a playing film lost the last position, and could leave the process
/// hanging.
class AppQuit with WindowListener {
  AppQuit._();
  static final AppQuit _instance = AppQuit._();

  /// Closes the web window; set while there is one.
  static Future<void> Function()? closeWeb;
  static bool _quitting = false;

  /// Desktop, once at start.
  static Future<void> watchCloseButton() async {
    windowManager.addListener(_instance);
    await windowManager.setPreventClose(true);
  }

  @override
  void onWindowClose() => now();

  static Future<void> now() async {
    if (_quitting) return;
    _quitting = true;
    // seen as closed at once; what is left to do takes a moment
    unawaited(windowManager.hide().catchError((Object e) => appLog('quit: hide: $e')));
    for (final step in [PlaybackController.saveAndStop, Downloads.instance.settle, ?closeWeb]) {
      try {
        await step().timeout(const Duration(seconds: 6));
      } catch (e) {
        appLog('quit: $e');
      }
    }
    exit(0);
  }
}
