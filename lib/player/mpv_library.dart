import 'dart:async';
import 'dart:ffi';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:media_kit/media_kit.dart';

import '../util/log.dart';
import '../util/server_line.dart';
import 'film_links.dart';
import 'hdr/renderer.dart';
import 'player_host.dart';
import 'player_settings.dart';

/// Which libmpv this run of the app uses. iOS can ship two: MpvNext (mpv 0.42, tool/ios_mpv/build.sh: pictures from
/// the chip straight to the screen, HDR, libplacebo on Metal) and media-kit's (mpv 0.36, OpenGL ES into a texture, SDR
/// output), used when "Bộ kết xuất video" is GPU cũ or the new one does not work on the device. Everywhere else there
/// is one library and [next] is false.
class MpvLibrary {
  MpvLibrary._();

  static const _nextPath = 'MpvNext.framework/MpvNext';

  /// The app was built with the second library.
  static final bool hasNext = Platform.isIOS && _opens(_nextPath);

  /// Decided once: a loaded libmpv cannot be swapped while the app runs.
  static final bool next =
      hasNext &&
      PlayerSettings.renderer != VideoRenderer.legacy &&
      !PlayerSettings.gpuNextFailed &&
      PlayerSettings.nextDied < 2;

  /// iOS "Tự động": decoded pictures go to iOS as they are, on the screen and in Picture in Picture; mpv only draws
  /// the films that need it. False = mpv draws all of them (GPU Next).
  static final bool direct = next && PlayerSettings.renderer == VideoRenderer.auto;

  /// iOS with media-kit's library: 10-bit video arrives as 8-bit BGRA and needs the P010 detour.
  static bool get iosLegacy => Platform.isIOS && !next;

  /// Call after [PlayerSettings.load].
  static void ensureInitialized() {
    MediaKit.ensureInitialized(libmpv: next ? _nextPath : null);
    if (FilmLinks.onWanted == null) {
      FilmLinks.onWanted = PlayerHost.warmUp;
      // once the app has come up, and before most viewers have found their film
      Timer(const Duration(seconds: 6), () {
        PlayerHost.warmUp();
        ServerLine.greet();
      });
    }
    if (hasNext) {
      appLog('mpv: ${direct ? 'libmpv mới, hình đi thẳng ra màn hình' : next ? 'libmpv mới, GPU Next (Metal)' : 'GPU cũ (OpenGL ES)'}');
    }
  }

  static AppLifecycleListener? _watching;
  static bool _proven = false;

  /// A film is about to open. An app that dies before [worked] leaves a mark: after two of them in a row the next
  /// start uses media-kit's library again.
  static Future<void> opening() async {
    if (!next || _proven || _watching != null) return;
    // leaving the app is no crash, whatever happens to it afterwards
    _watching = AppLifecycleListener(onStateChange: (s) {
      if (s == AppLifecycleState.paused || s == AppLifecycleState.detached) unawaited(closed());
    });
    PlayerSettings.nextDied++;
    await PlayerSettings.saveNextDied();
  }

  /// A picture is up.
  static Future<void> worked() async {
    if (!next || _proven) return;
    _proven = true;
    await closed();
  }

  /// The player was closed in good order, or the app left the screen.
  static Future<void> closed() async {
    _watching?.dispose();
    _watching = null;
    if (PlayerSettings.nextDied == 0) return;
    PlayerSettings.nextDied = 0;
    await PlayerSettings.saveNextDied();
  }

  static bool _opens(String path) {
    try {
      DynamicLibrary.open(path);
      return true;
    } on ArgumentError {
      return false;
    }
  }
}
