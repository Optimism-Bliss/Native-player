import 'package:flutter_test/flutter_test.dart';
import 'package:torbox_strm_player/player/picture_zoom.dart';

void main() {
  const scope = 2.4, screen = 16 / 10;

  test('cover scale: the short side reaches the edges', () {
    expect(PictureZoom.coverScale(scope, screen), closeTo(1.5, 1e-9));
    expect(PictureZoom.coverScale(4 / 3, screen), closeTo(1.2, 1e-9));
    expect(PictureZoom.coverScale(screen, screen), closeTo(1, 1e-9));
  });

  test('zoom keeps the pinched point in place', () {
    const at = Offset(0.2, 0);
    final z = PictureZoom.none.pinched(2, Offset.zero, at, video: screen, screen: screen);
    expect(z.scale, 2);
    // the point (0.2) was at 0.2 of the picture; enlarged twice it is at 0.4 from the picture's middle
    expect(z.offset.dx + 0.2 * 2, closeTo(0.2, 1e-9));
  });

  test('limits: never smaller than the screen, never beyond the edge of the picture', () {
    expect(PictureZoom.none.pinched(0.5, Offset.zero, Offset.zero, video: scope, screen: screen).scale, 1);
    expect(PictureZoom.none.pinched(50, Offset.zero, Offset.zero, video: scope, screen: screen).scale, PictureZoom.maxScale);
    final z = const PictureZoom(scale: 1.2).pinched(1, const Offset(5, 5), Offset.zero, video: scope, screen: screen);
    expect(z.offset.dx, closeTo(0.1, 1e-9));
    expect(z.offset.dy, 0); // still black bars above and below: stays centred
  });

  test('mpv options', () {
    expect(PictureZoom.none.options(scope, screen), {'video-zoom': '0', 'video-pan-x': '0', 'video-pan-y': '0'});
    final o = const PictureZoom(scale: 2, offset: Offset(0.5, 0)).options(screen, screen);
    expect(o['video-zoom'], '1.00000');
    expect(o['video-pan-x'], '0.25000');
  });
}
