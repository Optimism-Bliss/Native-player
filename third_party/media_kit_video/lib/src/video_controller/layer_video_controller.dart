import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:media_kit/media_kit.dart';
import 'package:synchronized/synchronized.dart';

import 'package:media_kit_video/src/video_controller/platform_video_controller.dart';

/// TorBox STRM, iOS: mpv puts the picture on the screen itself instead of handing frames to a Flutter texture. Needs
/// the newer libmpv (MpvNext.framework, tool/ios_mpv) and `VideoControllerConfiguration(vo: …)` with
/// - [direct]: pictures decoded by the chip go to iOS as they are, which also shows them in Picture in Picture;
/// - [drawn]: libplacebo draws them (Dolby Vision, colour adjustments), HDR reaches the screen, no Picture in Picture.
///
/// The view covers the whole [Video] widget and mpv places the picture in it: [setPadAspect] has nothing to do.
class LayerVideoController extends PlatformVideoController {
  LayerVideoController._(super.player, super.configuration, this._handle, this._ids);

  static const direct = 'avfoundation';
  static const drawn = 'gpu-next';

  static bool wants(VideoControllerConfiguration c) =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS && (c.vo == direct || c.vo == drawn);

  static const _type = 'media_kit_video/layer';
  static const _channel = MethodChannel(_type);
  static final _controllers = <String, LayerVideoController>{};

  final String _handle;

  /// `--wid` for each output.
  final Map<String, String> _ids;
  final _lock = Lock();

  /// The output in use.
  String get vo => _vo;
  late String _vo = configuration.vo!;

  static Future<PlatformVideoController> create(Player player, VideoControllerConfiguration configuration) async {
    final handle = '${await player.handle}';
    final existing = _controllers[handle];
    if (existing != null) return existing;
    _channel.setMethodCallHandler(_onCall);
    final made = await _channel.invokeMapMethod<String, Object?>('create', {'handle': handle});
    final metal = made?['metal'], surface = made?['surface'];
    if (metal is! String || surface is! String) throw StateError('no picture layer');
    // How much brighter than SDR white the screen can go (1 = no HDR output).
    final headroom = (made?['headroom'] as num?)?.toDouble() ?? 1;
    final c = LayerVideoController._(player, configuration, handle, {direct: surface, drawn: metal});
    _controllers[handle] = c;
    player.platform?.release.add(c._dispose);
    for (final (k, v) in [
      ('gpu-api', 'vulkan'),
      ('gpu-context', 'moltenvk'),
      ('hwdec', configuration.hwdec ?? 'videotoolbox'),
      // HDR goes out as HDR when the screen can show it; otherwise libplacebo maps it to SDR
      ('target-colorspace-hint', headroom > 1 ? 'yes' : 'no'),
    ]) {
      await c._set(k, v);
    }
    await c._open();
    await c._set('vid', 'auto');
    c._size(made!);
    c.id.value = 0;
    return c;
  }

  /// ORDER IS IMPORTANT: the output opens as soon as a file has video and `vo` is set.
  Future<void> _open() async {
    await _channel.invokeMethod<void>('use', {'handle': _handle, 'vo': _vo});
    await _set('wid', _ids[_vo]!);
    await _set('vo', _vo);
  }

  /// Another output for the film that is playing or about to; null: the one of [configuration].
  Future<void> setVoOverride(String? vo) => _lock.synchronized(() async {
        final next = vo ?? configuration.vo!;
        if (next == _vo) return;
        _vo = next;
        await _set('vo', 'null');
        await _open();
        // the still frame of a paused film
        if (!player.state.playing && player.state.width != null) await player.seek(player.state.position);
      });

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

  /// [drawn]: mpv looks at the layer's size whenever its output wakes up. Playing, that is every frame; paused, a
  /// picture option is nudged and put back, which redraws the still frame without a seek. [direct] is woken up itself.
  Future<void> _redraw() async {
    if (_vo == direct || player.state.playing || player.state.width == null) return;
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
