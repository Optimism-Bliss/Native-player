import 'dart:convert';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:shared_preferences/shared_preferences.dart';

/// How the picture is enlarged to the screen (desktop). Off: mpv draws at the film's size and Flutter stretches that.
/// All others let mpv draw at the size of the screen; the anime ones also run Anime4K (assets/anime4k, MIT).
enum Sharpen {
  off('Tắt'),
  film('Phim thường'),
  animeLight('Hoạt hình nhẹ'),
  anime('Hoạt hình vừa'),
  animeStrong('Hoạt hình mạnh');

  const Sharpen(this.label);
  final String label;

  static Sharpen parse(Object? name) => values.where((v) => v.name == name).firstOrNull ?? off;

  /// Anime4K "mode A" at three sizes of network.
  List<String> get _shaders => switch (this) {
    off || film => const [],
    animeLight => const ['Clamp_Highlights', 'Restore_CNN_S', 'Upscale_CNN_x2_S'],
    anime => const ['Clamp_Highlights', 'Restore_CNN_M', 'Upscale_CNN_x2_M', 'AutoDownscalePre_x2', 'AutoDownscalePre_x4', 'Upscale_CNN_x2_S'],
    animeStrong => const ['Clamp_Highlights', 'Restore_CNN_VL', 'Upscale_CNN_x2_VL', 'AutoDownscalePre_x2', 'AutoDownscalePre_x4', 'Upscale_CNN_x2_M'],
  };

  /// Files for a film of this size. None above Full HD (nothing to gain, and far too much work for the GPU) nor for
  /// HDR, which the networks do not know.
  List<String> shadersFor({required int width, required int height, required bool hdr}) =>
      hdr || width <= 0 || width > 2048 || height > 1200 ? const [] : [for (final s in _shaders) 'Anime4K_$s.glsl'];

  static final allShaders = {for (final v in values) ...v._shaders.map((s) => 'Anime4K_$s.glsl')};
}

/// Picture settings of one show (a film without a group: of that film). mpv only.
class PictureTuning {
  const PictureTuning({this.sharpen, this.brightness = 0, this.contrast = 0, this.saturation = 0});

  /// null = as in the player settings.
  final Sharpen? sharpen;

  /// mpv's own scale, −100 … 100; the sheet offers half of it.
  final int brightness, contrast, saturation;
  static const range = 50;

  bool get isDefault => sharpen == null && !hasColour;
  bool get hasColour => brightness != 0 || contrast != 0 || saturation != 0;

  PictureTuning withSharpen(Sharpen s) => PictureTuning(sharpen: s, brightness: brightness, contrast: contrast, saturation: saturation);
  PictureTuning withColour({int? brightness, int? contrast, int? saturation}) => PictureTuning(
    sharpen: sharpen,
    brightness: brightness ?? this.brightness,
    contrast: contrast ?? this.contrast,
    saturation: saturation ?? this.saturation,
  );

  static const _prefix = 'picture:';
  static const _orderKey = 'picture_order';

  /// Shows remembered at most; the oldest changed are dropped.
  static const keep = 300;

  static Future<PictureTuning> load(String show) async {
    final raw = (await SharedPreferences.getInstance()).getString('$_prefix$show');
    try {
      final j = jsonDecode(raw ?? '{}');
      if (j is! Map) return const PictureTuning();
      int n(String k) => j[k] is int ? (j[k] as int).clamp(-range, range) : 0;
      return PictureTuning(
        sharpen: j['s'] == null ? null : Sharpen.parse(j['s']),
        brightness: n('b'),
        contrast: n('c'),
        saturation: n('m'),
      );
    } on FormatException {
      return const PictureTuning();
    }
  }

  Future<void> save(String show) async {
    if (show.isEmpty) return;
    final p = await SharedPreferences.getInstance();
    final was = p.getStringList(_orderKey) ?? const <String>[];
    final order = [...was]..remove(show);
    final text = isDefault ? null : jsonEncode({'s': ?sharpen?.name, 'b': brightness, 'c': contrast, 'm': saturation});
    // each of these writes all preferences on Windows and Linux: nothing twice
    if (text != p.getString('$_prefix$show')) await (text == null ? p.remove('$_prefix$show') : p.setString('$_prefix$show', text));
    if (text != null) order.add(show);
    while (order.length > keep) {
      await p.remove('$_prefix${order.removeAt(0)}');
    }
    if (!listEquals(order, was)) await p.setStringList(_orderKey, order);
  }
}
