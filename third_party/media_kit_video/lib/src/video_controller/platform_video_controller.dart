/// This file is a part of media_kit (https://github.com/media-kit/media-kit).
///
/// Copyright © 2021 & onwards, Hitesh Kumar Saini <saini123hitesh@gmail.com>.
/// All rights reserved.
/// Use of this source code is governed by MIT license that can be found in the LICENSE file.
import 'dart:async';
import 'package:flutter/widgets.dart';

import 'package:media_kit/media_kit.dart';

import 'package:media_kit_video/src/video_controller/video_controller.dart';

/// {@template platform_video_controller}
///
/// PlatformVideoController
/// -----------------------
///
/// This class provides the interface for platform specific [VideoController] implementations.
/// The platform specific implementations are expected to implement the methods accordingly.
///
/// The subclasses are then used in composition with the [VideoController] class, based on the platform the application is running on.
///
/// {@endtemplate}
abstract class PlatformVideoController {
  /// The [Player] instance associated with this instance.
  final Player player;

  /// User defined configuration for [VideoController].
  final VideoControllerConfiguration configuration;

  /// Texture ID of the video output, registered with Flutter engine by the native implementation.
  final ValueNotifier<int?> id = ValueNotifier<int?>(null);

  /// [Rect] of the video output, received from the native implementation.
  final ValueNotifier<Rect?> rect = ValueNotifier<Rect?>(null);

  /// {@macro platform_video_controller}
  PlatformVideoController(
    this.player,
    this.configuration,
  );

  /// Sets the required size of the video output.
  /// This may yield substantial performance improvements if a small [width] & [height] is specified.
  ///
  /// Remember:
  /// * “Premature optimization is the root of all evil”
  /// * “With great power comes great responsibility”
  Future<void> setSize({
    int? width,
    int? height,
  });

  /// TorBox STRM: widen the video output to this aspect ratio (width / height) with black bars drawn
  /// by mpv itself, so subtitles can sit in the bars (letterboxed films). `null`: output = video size.
  double? padAspect;

  /// Sets [padAspect] and resizes the output. Default: not supported (no-op).
  Future<void> setPadAspect(double? aspect) async {
    padAspect = aspect;
  }

  /// TorBox STRM: draw the video output at this size (screen pixels), so that mpv does the scaling to the screen and
  /// not Flutter, and draws subtitles with the pixels of the screen. `null`: output = video size, see [padAspect].
  /// Default: not supported (no-op).
  Future<void> setOutputSize((int, int)? size) async {}

  final Stopwatch _padClock = Stopwatch()..start();
  int _padRequest = 0;
  Duration? _padLast;

  /// At most one resize every [every] while the window is dragged or a PiP animation runs: each one allocates new
  /// textures. The first is immediate (rotation), the last one always goes through. False = a newer one took over.
  @protected
  Future<bool> padTurn({Duration every = const Duration(milliseconds: 150)}) async {
    final id = ++_padRequest;
    final last = _padLast;
    if (last != null) {
      final left = every - (_padClock.elapsed - last);
      if (left > Duration.zero) await Future<void>.delayed(left);
    }
    if (id != _padRequest) return false;
    _padLast = _padClock.elapsed;
    return true;
  }

  /// Output size for a video of [w] × [h] padded to [aspect]. Not smaller than the video, unless the padded side would
  /// exceed [maxSide] (4K film on a portrait phone: 3840 × 8300, over the texture limit of many GPUs): then the whole
  /// output is scaled down to it.
  static (int, int) paddedSize(int w, int h, double? aspect, {int maxSide = 8192}) {
    if (aspect == null || !aspect.isFinite || aspect <= 0 || w <= 0 || h <= 0) return (w, h);
    final video = w / h;
    if ((video - aspect).abs() < 0.01) return (w, h);
    // even sizes: some GPU drivers dislike odd surface sizes
    int even(double v) => (v.round() + 1) & ~1;
    final (pw, ph) = aspect > video ? (even(h * aspect), h) : (w, even(w / aspect));
    final longest = pw > ph ? pw : ph;
    if (longest <= maxSide || longest == w || longest == h) return (pw, ph);
    final k = maxSide / longest;
    return (even(pw * k), even(ph * k));
  }

  /// [size] made to fit a [screen] (either way up), same shape. The picture of a 4K film on a 2.5K tablet is scaled once,
  /// by mpv, instead of being drawn in 4K and scaled again by Flutter.
  static (int, int) withinScreen((int, int) size, (int, int)? screen) {
    final (w, h) = size;
    if (screen == null || screen.$1 <= 0 || screen.$2 <= 0 || w <= 0 || h <= 0) return size;
    int long((int, int) s) => s.$1 > s.$2 ? s.$1 : s.$2;
    int short((int, int) s) => s.$1 > s.$2 ? s.$2 : s.$1;
    final a = long(screen) / long(size), b = short(screen) / short(size);
    final k = a < b ? a : b;
    if (k >= 0.95) return size;
    int even(double v) => (v.round() + 1) & ~1;
    return (even(w * k), even(h * k));
  }

  /// A [Future] that completes when the first video frame has been rendered.
  Future<void> get waitUntilFirstFrameRendered =>
      waitUntilFirstFrameRenderedCompleter.future;

  /// [Completer] used to signal the decoding & rendering of the first video frame.
  /// Use [waitUntilFirstFrameRendered] to wait for the first frame to be rendered.
  @protected
  final waitUntilFirstFrameRenderedCompleter = Completer<void>();

  void dispose() {
    id.dispose();
    rect.dispose();
  }
}

/// {@template video_controller_configuration}
///
/// VideoControllerConfiguration
/// ----------------------------
/// Configurable options for customizing the [VideoController] behavior.
///
/// {@endtemplate}
class VideoControllerConfiguration {
  /// Sets the [`--vo`](https://mpv.io/manual/stable/#options-vo) property on native backend.
  ///
  /// Default: Platform specific.
  /// * Windows, GNU/Linux, macOS & iOS: `libmpv`
  /// * Android: `gpu`
  final String? vo;

  /// Sets the [`--hwdec`](https://mpv.io/manual/stable/#options-hwdec) property on native backend.
  ///
  /// Default: Platform specific.
  /// * Windows, GNU/Linux, macOS & iOS : `auto`
  /// * Android: `auto-safe`
  final String? hwdec;

  /// The scale for the video output.
  /// This may be used for performance reasons. Specifying this option will cause [width] & [height] to be ignored.
  ///
  /// Default: `1.0`
  final double scale;

  /// The fixed width for the video output.
  /// This may be used for performance reasons.
  ///
  /// Default: `null`
  final int? width;

  /// The fixed height for the video output.
  /// This may be used for performance reasons.
  ///
  /// Default: `null`
  final int? height;

  /// Whether to enable hardware acceleration.
  ///
  /// DO NOT DISABLE THIS OPTION MEANINGLESSLY.
  /// THE BATTERY WILL DRAIN, THE DEVICE MAY HEAT UP & CPU USAGE WILL BE HIGH.
  ///
  /// Default: `true`
  final bool enableHardwareAcceleration;

  /// Whether to attach `android.view.Surface` after video parameters are known.
  ///
  /// Default:
  /// * [vo] == gpu : `true`
  /// * [vo] != gpu : `false`
  final bool? androidAttachSurfaceAfterVideoParameters;

  /// {@macro video_controller_configuration}
  const VideoControllerConfiguration({
    this.vo,
    this.hwdec,
    this.width,
    this.height,
    this.scale = 1.0,
    this.enableHardwareAcceleration = true,
    this.androidAttachSurfaceAfterVideoParameters,
  });

  /// Returns a copy of this class with the given fields replaced by the new values.
  VideoControllerConfiguration copyWith({
    String? vo,
    String? hwdec,
    double? scale,
    int? width,
    int? height,
    bool? enableHardwareAcceleration,
    bool? androidAttachSurfaceAfterVideoParameters,
  }) =>
      VideoControllerConfiguration(
        vo: vo ?? this.vo,
        hwdec: hwdec ?? this.hwdec,
        scale: scale ?? this.scale,
        width: width ?? this.width,
        height: height ?? this.height,
        enableHardwareAcceleration:
            enableHardwareAcceleration ?? this.enableHardwareAcceleration,
        androidAttachSurfaceAfterVideoParameters:
            androidAttachSurfaceAfterVideoParameters ??
                this.androidAttachSurfaceAfterVideoParameters,
      );
}
