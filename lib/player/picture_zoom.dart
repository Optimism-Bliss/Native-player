import 'dart:math';
import 'dart:ui';

/// Pinch zoom of the picture, worked out for mpv (`video-zoom`, `video-pan-x/y`): mpv scales the film itself, so
/// subtitles keep their size and place. [scale] 1 = the whole picture on the screen ("Vừa màn hình").
class PictureZoom {
  const PictureZoom({this.scale = 1, this.offset = Offset.zero});

  static const maxScale = 5.0;
  static const none = PictureZoom();

  final double scale;

  /// How far the picture is moved from the middle, in parts of the screen's width and height.
  final Offset offset;

  bool get isNone => scale <= 1;

  /// Shape of the picture at scale 1, in parts of the screen: one side is 1. [video] and [screen] are width / height.
  static Size fitted(double video, double screen) => video > screen ? Size(1, screen / video) : Size(video / screen, 1);

  /// The scale at which the picture just covers the screen.
  static double coverScale(double video, double screen) {
    final f = fitted(video, screen);
    return 1 / min(f.width, f.height);
  }

  /// Two fingers: [factor] = how much further apart they are, [moved] = how far they went (parts of the screen), [at] =
  /// the point between them, which keeps its place in the picture (from the middle of the screen, parts of it).
  PictureZoom pinched(double factor, Offset moved, Offset at, {required double video, required double screen}) {
    final next = (scale * factor).clamp(1.0, maxScale);
    final k = next / scale;
    return PictureZoom(scale: next, offset: at - (at - offset) * k + moved).within(video, screen);
  }

  /// No empty strip on one side while the picture is larger than the screen; centred along a side where it is not.
  PictureZoom within(double video, double screen) {
    final f = fitted(video, screen) * scale;
    final mx = max(0.0, (f.width - 1) / 2), my = max(0.0, (f.height - 1) / 2);
    return PictureZoom(scale: scale, offset: Offset(offset.dx.clamp(-mx, mx), offset.dy.clamp(-my, my)));
  }

  /// mpv's options. A shift is counted there in parts of the enlarged picture.
  Map<String, String> options(double video, double screen) {
    if (isNone) return const {'video-zoom': '0', 'video-pan-x': '0', 'video-pan-y': '0'};
    final z = within(video, screen);
    final f = fitted(video, screen) * scale;
    String n(double v) => v.toStringAsFixed(5);
    return {
      'video-zoom': n(log(scale) / ln2),
      'video-pan-x': n(z.offset.dx / f.width),
      'video-pan-y': n(z.offset.dy / f.height),
    };
  }

  @override
  bool operator ==(Object other) => other is PictureZoom && other.scale == scale && other.offset == offset;

  @override
  int get hashCode => Object.hash(scale, offset);

  @override
  String toString() => '${(scale * 100).round()}% $offset';
}
