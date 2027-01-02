/// This file is a part of media_kit (https://github.com/media-kit/media-kit).
///
/// Copyright © 2021 & onwards, Hitesh Kumar Saini <saini123hitesh@gmail.com>.
/// All rights reserved.
/// Use of this source code is governed by MIT license that can be found in the LICENSE file.
import 'dart:io';
import 'dart:async';
import 'dart:collection';
import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart';
import 'package:synchronized/synchronized.dart';

import 'package:media_kit/media_kit.dart';

import 'package:media_kit_video/src/utils/query_decoders.dart';
import 'package:media_kit_video/src/video_controller/platform_video_controller.dart';

/// {@template android_video_controller}
///
/// AndroidVideoController
/// ----------------------
///
/// The [PlatformVideoController] implementation based on native JNI & C/C++ used on Android.
///
/// {@endtemplate}
class AndroidVideoController extends PlatformVideoController {
  /// Whether [AndroidVideoController] is supported on the current platform or not.
  static bool get supported => Platform.isAndroid;

  /// Pointer address to the global object reference of `android.view.Surface` i.e. `(intptr_t)(*android.view.Surface)`.
  final ValueNotifier<int?> wid = ValueNotifier<int?>(null);

  /// [Lock] used to synchronize [onLoadHooks], [onUnloadHooks] & [subscription].
  final lock = Lock();

  NativePlayer get platform => player.platform as NativePlayer;

  /// `direct`: mpv has to be off the old surface before Android destroys it.
  Future<void> setProperty(String key, String value) async {
    await platform.setProperty(key, value, waitForInitialization: false, direct: true);
  }

  Future<void> setProperties(Map<String, String> properties) async {
    for (final entry in properties.entries) {
      await setProperty(entry.key, entry.value);
    }
  }

  /// TorBox STRM: per-file video output (e.g. `gpu-next` for a Dolby Vision profile 5 file) that survives the
  /// surface re-creation below (rotation, PiP); null = [configuration.vo].
  String? voOverride;

  /// Switches the video output now (when a surface is attached) and keeps it for later surface changes.
  Future<void> setVoOverride(String? vo) async {
    if (vo == voOverride) return;
    voOverride = vo;
    if ((wid.value ?? 0) != 0) await widListener();
  }

  /// Listener for updating the --wid property.
  Future<void> widListener() {
    return lock.synchronized(() async {
      final width = rect.value?.width.toInt() ?? 1;
      final height = rect.value?.height.toInt() ?? 1;
      final androidSurfaceSizeValue = [width, height].join('x');
      final widValue = wid.value?.toString() ?? '0';
      // When --wid is 0, vo=null is required to avoid SIGSEGV.
      final voValue = widValue == '0' ? 'null' : (voOverride ?? configuration.vo!);
      final vidValue = widValue == '0' ? 'no' : 'auto';
      // It is important to re-initialize --vo after --android-surface-size.
      await setProperty('vo', 'null');
      await setProperties(
        {
          // ORDER IS IMPORTANT.
          'android-surface-size': androidSurfaceSizeValue,
          'wid': widValue,
          'vo': voValue,
          // It is important to re-initialize --vid in-case of --vo=mediacodec_embed.
          // Not doing so causes error "Could not open codec." & video never gets rendered.
          if (configuration.vo == 'mediacodec_embed') 'vid': vidValue,
        },
      );
      // Instead of seeking to the start (Duration.zero), seek to the current playback position
      // without jumping the user to the start of the media.
      // TorBox STRM: only when paused (to redraw the still frame). While playing the next frame arrives on its own;
      // a seek makes a software-decoded 4K stream go back to the previous keyframe (1–3 s stall on resize).
      // Never before the first film ([_firstSurface]): the player waits for this controller there.
      if (_videoWidth > 0 && !player.state.playing) {
        final currentPosition = player.state.position;
        await player.seek(currentPosition);
      }
    });
  }

  /// [StreamSubscription] for listening to video [Rect].
  StreamSubscription<VideoParams>? videoParamsSubscription;

  /// {@macro android_video_controller}
  AndroidVideoController._(
    super.player,
    super.configuration,
  ) {
    wid.addListener(widListener);
    videoParamsSubscription = player.stream.videoParams.listen(
      (event) => lock.synchronized(() async {
        final int width;
        final int height;
        if (event.rotate == 0 || event.rotate == 180) {
          width = event.dw ?? 0;
          height = event.dh ?? 0;
        } else {
          // width & height are swapped for 90 or 270 degrees rotation.
          width = event.dh ?? 0;
          height = event.dw ?? 0;
        }

        if (width == 0 || height == 0) {
          return;
        }
        _videoWidth = width;
        _videoHeight = height;
        await _applySurfaceSize(inPlace: true);

        if (!waitUntilFirstFrameRenderedCompleter.isCompleted) {
          waitUntilFirstFrameRenderedCompleter.complete();
        }
      }),
    );
  }

  /// Without the native side: the surface is given by setting [rect] and [wid].
  @visibleForTesting
  factory AndroidVideoController.detached(Player player, VideoControllerConfiguration configuration) =>
      AndroidVideoController._(player, configuration);

  static (int, int)? get _screen {
    final displays = PlatformDispatcher.instance.displays;
    if (displays.isEmpty) return null;
    final size = displays.first.size;
    return (size.width.round(), size.height.round());
  }

  /// A surface of the size of the screen before the first film is opened. Waiting for the size of the film instead
  /// means that its decoder is opened without an output, thrown away after the first picture and opened again: some
  /// decoders fail or hang on that, and mpv then decodes the film with the CPU.
  Future<void> _firstSurface() async {
    final (width, height) = _screen ?? (1920, 1080);
    if (width <= 0 || height <= 0) return;
    final up = Completer<void>();
    void listener() {
      if ((wid.value ?? 0) != 0 && !up.isCompleted) up.complete();
    }

    wid.addListener(listener);
    try {
      await _channel.invokeMethod('VideoOutputManager.SetSurfaceSize', {
        'handle': (await player.handle).toString(),
        'width': width.toString(),
        'height': height.toString(),
        'keepSurface': 'false',
      });
      listener();
      await up.future.timeout(const Duration(seconds: 2));
      await lock.synchronized(() {}); // [widListener] has handed it to mpv
    } catch (e) {
      debugPrint('media_kit: first surface: $e'); // made when the size of the film is known, as before
    } finally {
      wid.removeListener(listener);
    }
  }

  int _videoWidth = 0;
  int _videoHeight = 0;

  /// Surface = [setOutputSize]; without one the video size, widened to [padAspect] when set (mpv draws the black bars),
  /// at most the size of the screen.
  ///
  /// [inPlace]: mpv resizes the buffers of the surface it already has: a redraw, instead of a new surface + vo, which
  /// makes mpv reopen the decoder and seek.
  Future<void> _applySurfaceSize({bool inPlace = false}) async {
    if (_videoWidth == 0 || _videoHeight == 0) return;
    final (width, height) = _outputSize ??
        PlatformVideoController.withinScreen(
          PlatformVideoController.paddedSize(_videoWidth, _videoHeight, padAspect, maxSide: 4096),
          _screen,
        );
    final isSame = width == rect.value?.width.toInt() && height == rect.value?.height.toInt();
    if (isSame) return;
    // the first surface is a 1 × 1 placeholder: replace it
    final keepSurface = inPlace && (wid.value ?? 0) != 0 && (rect.value?.width ?? 0) > 1;
    final handle = await player.handle;
    await _channel.invokeMethod(
      'VideoOutputManager.SetSurfaceSize',
      {
        'handle': handle.toString(),
        'width': width.toString(),
        'height': height.toString(),
        'keepSurface': keepSurface.toString(),
      },
    );
    if (keepSurface) await setProperty('android-surface-size', '${width}x$height');
    rect.value = Rect.fromLTWH(0.0, 0.0, width.toDouble(), height.toDouble());
    // Paused: the one redraw may still go to a buffer of the old size, so ask for the still frame again.
    if (keepSurface && !player.state.playing) await player.seek(player.state.position);
  }

  @override
  Future<void> setPadAspect(double? aspect) async {
    if (aspect == padAspect) return;
    padAspect = aspect;
    if (_outputSize == null) await _resize();
  }

  (int, int)? _outputSize;

  @override
  Future<void> setOutputSize((int, int)? size) async {
    if (size == _outputSize) return;
    _outputSize = size;
    await _resize();
  }

  int _resizes = 0;

  Future<void> _resize() async {
    // shape and size are often set for the same frame (into the small window and back): one resize for the two
    final turn = ++_resizes;
    await Future<void>.delayed(Duration.zero);
    if (turn != _resizes || !await padTurn()) return;
    await lock.synchronized(() => _applySurfaceSize(inPlace: true));
  }

  /// {@macro android_video_controller}
  static Future<PlatformVideoController> create(
    Player player,
    VideoControllerConfiguration configuration,
  ) async {
    Future<String> getHwdec() async {
      // Enforce software rendering in emulators (TorBox STRM: also when a decoder is asked for).
      bool hw = configuration.enableHardwareAcceleration;
      final bool isEmulator = await _channel.invokeMethod('Utils.IsEmulator');
      if (isEmulator && !const bool.fromEnvironment('EMULATOR_HWDEC')) {
        hw = false;
        debugPrint('media_kit: Emulator detected.');
        debugPrint('media_kit: Enforcing S/W rendering.');
      }
      return hw ? configuration.hwdec ?? 'auto-safe' : 'no';
    }

    // Update [configuration] to have default values.
    configuration = configuration.copyWith(
      vo: configuration.vo ?? 'gpu',
      hwdec: await getHwdec(),
    );

    // Retrieve the native handle of the [Player].
    final handle = await player.handle;
    // Return the existing [VideoController] if it's already created.
    if (_controllers.containsKey(handle)) {
      return _controllers[handle]!;
    }

    // In case no video-decoders are found, this means media_kit_libs_***_audio is being used.
    // Thus, --vid=no is required to prevent libmpv from trying to decode video (otherwise bad things may happen).
    //
    // Search for common H264 decoder to check if video support is available.
    final decoders = await queryDecoders(handle);
    if (!decoders.contains('h264')) {
      throw UnsupportedError(
        '[VideoController] is not available.'
        ' '
        'Please use media_kit_libs_***_video instead of media_kit_libs_***_audio.',
      );
    }

    // Creation:
    final controller = AndroidVideoController._(
      player,
      configuration,
    );

    // Register [_dispose] for execution upon [Player.dispose].
    player.platform?.release.add(controller._dispose);

    // Store the [VideoController] in the [_controllers].
    _controllers[handle] = controller;

    await _channel.invokeMethod(
      'VideoOutputManager.Create',
      {
        'handle': handle.toString(),
      },
    );

    await controller.setProperties(
      {
        // It is necessary to set vo=null here to avoid SIGSEGV, --wid must be assigned before vo=gpu is set.
        'vo': 'null',
        'hwdec': configuration.hwdec!,
        'vid': 'auto',
        'opengl-es': 'yes',
        'force-window': 'yes',
        'gpu-context': 'android',
        'sub-use-margins': 'no',
        'sub-font-provider': 'none',
        'sub-scale-with-window': 'yes',
        'hwdec-codecs': 'h264,hevc,mpeg4,mpeg2video,vp8,vp9,av1',
      },
    );

    await controller._firstSurface();

    // Return the [PlatformVideoController].
    return controller;
  }

  /// Sets the required size of the video output.
  /// This may yield substantial performance improvements if a small [width] & [height] is specified.
  ///
  /// Remember:
  /// * “Premature optimization is the root of all evil”
  /// * “With great power comes great responsibility”
  @override
  Future<void> setSize({
    int? width,
    int? height,
  }) {
    throw UnsupportedError(
      '[AndroidVideoController.setSize] is not available on Android',
    );
  }

  /// Disposes the instance. Releases allocated resources back to the system.
  Future<void> _dispose() async {
    super.dispose();
    wid.dispose();
    wid.removeListener(widListener);
    await videoParamsSubscription?.cancel();
    final handle = await player.handle;
    _controllers.remove(handle);
    await _channel.invokeMethod(
      'VideoOutputManager.Dispose',
      {
        'handle': handle.toString(),
      },
    );
  }

  /// Currently created [AndroidVideoController]s.
  static final _controllers = HashMap<int, AndroidVideoController>();

  /// [MethodChannel] for invoking platform specific native implementation.
  static final _channel =
      const MethodChannel('com.alexmercerind/media_kit_video')
        ..setMethodCallHandler(
          (MethodCall call) async {
            try {
              debugPrint(call.method.toString());
              debugPrint(call.arguments.toString());
              switch (call.method) {
                case 'VideoOutput.Resize':
                  {
                    // Notify about updated texture ID & [Rect].
                    final int handle = call.arguments['handle'];
                    final Rect rect = Rect.fromLTWH(
                      call.arguments['rect']['left'] * 1.0,
                      call.arguments['rect']['top'] * 1.0,
                      call.arguments['rect']['width'] * 1.0,
                      call.arguments['rect']['height'] * 1.0,
                    );
                    final int id = call.arguments['id'];
                    final int wid = call.arguments['wid'];
                    _controllers[handle]?.rect.value = rect;
                    _controllers[handle]?.id.value = id;
                    _controllers[handle]?.wid.value = wid;
                    break;
                  }
                case 'VideoOutput.WaitUntilFirstFrameRenderedNotify':
                  {
                    // Notify about updated texture ID & [Rect].
                    final int handle = call.arguments['handle'];
                    debugPrint(handle.toString());
                    // Notify about the first frame being rendered.
                    final completer = _controllers[handle]
                        ?.waitUntilFirstFrameRenderedCompleter;
                    if (!(completer?.isCompleted ?? true)) {
                      completer?.complete();
                    }
                    break;
                  }
                default:
                  {
                    break;
                  }
              }
            } catch (exception, stacktrace) {
              debugPrint(exception.toString());
              debugPrint(stacktrace.toString());
            }
          },
        );
}
