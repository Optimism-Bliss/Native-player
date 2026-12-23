import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:media_kit_video/src/video_controller/platform_video_controller.dart';

class _FakePlayer extends Fake implements Player {}

class _Controller extends PlatformVideoController {
  _Controller() : super(_FakePlayer(), const VideoControllerConfiguration());
  final applied = <double?>[];

  @override
  Future<void> setPadAspect(double? aspect) async {
    if (aspect == padAspect) return;
    padAspect = aspect;
    if (await padTurn(every: const Duration(milliseconds: 60))) applied.add(padAspect);
  }

  @override
  Future<void> setSize({int? width, int? height}) async {}
}

void main() {
  test('đổi cỡ lẻ (xoay máy) áp dụng ngay', () async {
    final c = _Controller();
    await c.setPadAspect(2.22);
    expect(c.applied, [2.22]);
    await Future<void>.delayed(const Duration(milliseconds: 80));
    final sw = Stopwatch()..start();
    await c.setPadAspect(0.45);
    expect(c.applied, [2.22, 0.45]);
    expect(sw.elapsedMilliseconds, lessThan(40));
  });

  test('kéo cửa sổ liên tục: gộp bớt, cỡ cuối luôn được áp dụng', () async {
    final c = _Controller();
    final all = <Future<void>>[];
    for (var i = 0; i < 40; i++) {
      all.add(c.setPadAspect(1 + i / 100));
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    await Future.wait(all);
    expect(c.applied.first, 1);
    expect(c.applied.last, closeTo(1.39, 1e-6));
    expect(c.applied.length, lessThan(12));
  });
}
