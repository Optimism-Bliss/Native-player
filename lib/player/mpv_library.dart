import 'dart:ffi';
import 'dart:io';

import 'package:media_kit/media_kit.dart';

import '../util/log.dart';
import 'hdr/renderer.dart';
import 'player_settings.dart';

/// Which libmpv this run of the app uses. iOS can ship two: media-kit's (mpv 0.36, OpenGL ES into a texture, SDR
/// output) and MpvNext (mpv 0.42 + libplacebo on Metal, HDR output; tool/ios_mpv/build.sh), used when "Bộ kết xuất
/// video" is GPU Next. Everywhere else there is one library and [next] is false.
class MpvLibrary {
  MpvLibrary._();

  static const _nextPath = 'MpvNext.framework/MpvNext';

  /// The app was built with the second library.
  static final bool hasNext = Platform.isIOS && _opens(_nextPath);

  /// Decided once: a loaded libmpv cannot be swapped while the app runs.
  static final bool next = hasNext && PlayerSettings.renderer == VideoRenderer.gpuNext && !PlayerSettings.gpuNextFailed;

  /// iOS with media-kit's library: 10-bit video arrives as 8-bit BGRA and needs the P010 detour.
  static bool get iosLegacy => Platform.isIOS && !next;

  /// Call after [PlayerSettings.load].
  static void ensureInitialized() {
    MediaKit.ensureInitialized(libmpv: next ? _nextPath : null);
    if (hasNext) appLog('mpv: ${next ? 'GPU Next (Metal, libmpv mới)' : 'GPU cũ (OpenGL ES)'}');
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
