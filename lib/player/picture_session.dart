import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:path_provider/path_provider.dart';

import '../util/fullscreen.dart';
import '../util/log.dart';
import 'mpv_library.dart';
import 'picture_tuning.dart';
import 'pip.dart';
import 'playback_controller.dart';
import 'player_settings.dart';

/// Applies [PictureTuning] to the film playing in [c]. The libmpv instance is shared: [dispose] puts it back.
class PictureSession {
  PictureSession(this.c) {
    _params = c.player.stream.videoParams.listen((_) => _apply());
    unawaited(_start());
  }

  final PlaybackController c;
  late final StreamSubscription<VideoParams> _params;
  PictureTuning tuning = const PictureTuning();
  bool _closed = false;
  Size? _box;
  Size _area = Size.zero;
  bool _small = false;

  static bool get canSharpen => isDesktop;

  /// iOS: a film with colours of its own does not go into the small window.
  static bool get coloursCostPip => Pip.available && MpvLibrary.direct;
  Sharpen get sharpen => canSharpen ? tuning.sharpen ?? PlayerSettings.sharpen : Sharpen.off;

  String get _show {
    final group = c.request.group ?? '';
    return group.isNotEmpty ? group : c.current.key;
  }

  Future<void> _start() async {
    tuning = await PictureTuning.load(_show);
    await _apply();
  }

  /// [keep]: false while a slider is still on the move; the place where it is let go is the one to remember.
  Future<void> change(PictureTuning next, {bool keep = true}) async {
    tuning = next;
    await Future.wait([_apply(), if (keep) next.save(_show)]);
  }

  /// Size of the picture area in screen pixels.
  void box(Size pixels) => place(pixels, small: Platform.isAndroid && Pip.active.value);

  /// [small]: in Android's small window. The film's own size will do there, and it is not resized with every pinch.
  @visibleForTesting
  void place(Size pixels, {required bool small}) {
    // the window is announced before the page is laid out in its size, and so is its end: wait for that size
    if (pixels.isEmpty || small != _small && pixels == _area) return; // empty: the window is minimised
    _small = small;
    _area = pixels;
    final next = small ? Size.zero : pixels;
    if (next == _box) return;
    _box = next;
    unawaited(_apply());
  }

  /// mpv draws at the size of the picture area ([box]), not at that of the film: subtitles get the pixels of the screen.
  /// Drawn on a 720p picture and enlarged with it they are blurred, whatever the font. iOS: mpv's layer does so by itself.
  static bool get _drawsForScreen => isDesktop || Platform.isAndroid;

  /// What to ask of mpv for a picture area of [box]; null = the size of the film. To the pixel, odd sizes too: one more or
  /// less and Flutter scales the whole picture by a hair, which takes the edge off the subtitles.
  static (int, int)? outputSize(Size box) => box.isEmpty ? null : (box.width.round(), box.height.round());

  /// One change at a time, over sessions too: the last film's settings are taken back before the next one's are made.
  static Future<void> _last = Future.value();

  // What the player was last told.
  (int, int, int)? _colour;
  String _shaders = '';
  bool _fineScale = false;
  String? _plainScaler;

  Future<void> _apply() => _last = _last.then((_) => _applyNow()).catchError((Object e) {
    appLog('picture: $e');
  });

  Future<void> _applyNow() async {
    final n = c.player.platform;
    if (n is! NativePlayer) return;
    final box = _box;
    // kept when the film is closed: the next one is shown in the same place
    if (_drawsForScreen && !_closed && box != null) await c.video?.setOutputSize(outputSize(box));
    final t = _closed ? const PictureTuning() : tuning;
    final colour = (t.brightness, t.contrast, t.saturation);
    if (colour != (_colour ?? (0, 0, 0))) {
      await n.setProperties({'brightness': '${t.brightness}', 'contrast': '${t.contrast}', 'saturation': '${t.saturation}'});
    }
    _colour = colour;
    await c.useColours(!_closed && t.hasColour);
    if (!canSharpen) return;

    final mode = _closed ? Sharpen.off : sharpen;
    final on = mode != Sharpen.off;
    if (on != _fineScale) {
      if (on) _plainScaler ??= await n.getProperty('scale');
      final plain = _plainScaler ?? '';
      await n.setProperty('scale', on ? 'ewa_lanczossharp' : (plain.isEmpty ? 'lanczos' : plain));
      _fineScale = on;
    }

    final p = c.player.state.videoParams;
    final hdr = p.gamma == 'pq' || p.gamma == 'hlg';
    final names = mode.shadersFor(width: p.w ?? 0, height: p.h ?? 0, hdr: hdr);
    if (names.join() == _shaders) return;
    final dir = names.isEmpty ? null : await _unpacked;
    // one by one: the separator of the list option differs between systems and may be part of a path
    await n.command(['change-list', 'glsl-shaders', 'clr', '']);
    if (dir != null) {
      for (final f in names) {
        await n.command(['change-list', 'glsl-shaders', 'append', '$dir${Platform.pathSeparator}$f']);
      }
    }
    _shaders = names.join();
    appLog('picture: ${mode.name}, ${p.w}x${p.h} -> ${_box?.width.round()}x${_box?.height.round()}, ${names.length} shaders');
  }

  /// mpv reads shaders from files.
  static final Future<String?> _unpacked = _unpack();
  static Future<String?> _unpack() async {
    try {
      final dir = Directory('${(await getApplicationSupportDirectory()).path}${Platform.pathSeparator}anime4k');
      await dir.create(recursive: true);
      for (final f in Sharpen.allShaders) {
        final data = await rootBundle.load('assets/anime4k/$f');
        final out = File('${dir.path}${Platform.pathSeparator}$f');
        if (await out.exists() && await out.length() == data.lengthInBytes) continue;
        await out.writeAsBytes(data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes), flush: true);
      }
      return dir.path;
    } catch (e) {
      appLog('picture: shaders: $e');
      return null;
    }
  }

  void dispose() {
    if (_closed) return;
    _closed = true;
    unawaited(_params.cancel());
    unawaited(_apply());
  }
}
