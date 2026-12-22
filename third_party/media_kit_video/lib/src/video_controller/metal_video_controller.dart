import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:media_kit/media_kit.dart';

import 'package:media_kit_video/src/video_controller/platform_video_controller.dart';

/// TorBox STRM, iOS: mpv draws into a CAMetalLayer itself (`vo=gpu-next` on MoltenVK) instead of handing frames to a
/// Flutter texture, so HDR reaches the screen and libplacebo does the tone mapping / Dolby Vision. Needs a libmpv with
/// a `moltenvk` GPU context (MpvNext.framework, tool/ios_mpv) and `VideoControllerConfiguration(vo: 'gpu-next')`.
///
/// The layer covers the whole [Video] widget and mpv places the picture in it: [setPadAspect] has nothing to do.
class MetalVideoController extends PlatformVideoController {
  MetalVideoController._(super.player, super.configuration, this._handle, this.headroom);

  static bool wants(VideoControllerConfiguration c) =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS && c.vo == 'gpu-next';

  static const _type = 'media_kit_video/metal';
  static const _channel = MethodChannel(_type);
  static final _controllers = <String, MetalVideoController>{};

  final String _handle;

  /// How much brighter than SDR white the screen can go (1 = no HDR output).
  final double headroom;

  static Future<PlatformVideoController> create(Player player, VideoControllerConfiguration configuration) async {
    final handle = '${await player.handle}';
    final existing = _controllers[handle];
    if (existing != null) return existing;
    _channel.setMethodCallHandler(_onCall);
    final made = await _channel.invokeMapMethod<String, Object?>('create', {'handle': handle});
    final wid = made?['wid'];
    if (wid is! String) throw StateError('no Metal layer');
    final headroom = (made?['headroom'] as num?)?.toDouble() ?? 1;
    final c = MetalVideoController._(player, configuration, handle, headroom);
    _controllers[handle] = c;
    player.platform?.release.add(c._dispose);
    // ORDER IS IMPORTANT: the output opens as soon as a file has video and `vo` is set.
    for (final (k, v) in [
      ('wid', wid),
      ('gpu-api', 'vulkan'),
      ('gpu-context', 'moltenvk'),
      ('hwdec', configuration.hwdec ?? 'videotoolbox'),
      // HDR goes out as HDR when the screen can show it; otherwise libplacebo maps it to SDR
      ('target-colorspace-hint', headroom > 1 ? 'yes' : 'no'),
      ('vo', configuration.vo!),
      ('vid', 'auto'),
    ]) {
      await c._set(k, v);
    }
    c._size(made!);
    c.id.value = 0;
    return c;
  }

  Future<void> _set(String key, String value) =>
      (player.platform as NativePlayer).setProperty(key, value, waitForInitialization: false);

  void _size(Map<Object?, Object?> m) {
    final w = (m['width'] as num?)?.toDouble() ?? 0, h = (m['height'] as num?)?.toDouble() ?? 0;
    if (w > 0 && h > 0) rect.value = Rect.fromLTWH(0, 0, w, h);
  }

  static Future<void> _onCall(MethodCall call) async {
    final args = call.arguments;
    if (call.method != 'changed' || args is! Map) return;
    final c = _controllers[args['handle']];
    if (c == null) return;
    c._size(args);
    if (!c.waitUntilFirstFrameRenderedCompleter.isCompleted) c.waitUntilFirstFrameRenderedCompleter.complete();
    await c._redraw();
  }

  /// mpv looks at the layer's size whenever its output wakes up. Playing, that is every frame; paused, a picture
  /// option is nudged and put back, which redraws the still frame without a seek.
  Future<void> _redraw() async {
    if (player.state.playing || player.state.width == null) return;
    await _set('video-pan-y', '0.00001');
    await _set('video-pan-y', '0');
  }

  /// The picture, to fill the area given to it. Touches go through to Flutter.
  Widget view() => UiKitView(
        key: ValueKey(_handle),
        viewType: _type,
        creationParams: {'handle': _handle},
        creationParamsCodec: const StandardMessageCodec(),
        hitTestBehavior: PlatformViewHitTestBehavior.transparent,
      );

  @override
  Future<void> setSize({int? width, int? height}) async {}

  Future<void> _dispose() async {
    super.dispose();
    _controllers.remove(_handle);
    await _channel.invokeMethod<void>('dispose', {'handle': _handle});
  }
}
