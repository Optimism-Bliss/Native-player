import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit_video/src/video_controller/platform_video_controller.dart';

void main() {
  test('khung mpv đệm theo tỉ lệ màn hình', () {
    // phim 2.39:1 (1920×804) trên điện thoại ngang 20:9 → cao thêm, có viền trên / dưới trong khung mpv
    final (w, h) = PlatformVideoController.paddedSize(1920, 804, 2400 / 1080);
    expect(w, 1920);
    expect(h, greaterThan(804));
    expect((w / h - 2400 / 1080).abs(), lessThan(0.01));
    // phim 4:3 trên màn 16:9 → rộng thêm (viền trái / phải)
    final (w2, h2) = PlatformVideoController.paddedSize(1440, 1080, 16 / 9);
    expect(h2, 1080);
    expect(w2, greaterThan(1440));
    // cùng tỉ lệ / tắt đệm: giữ nguyên
    expect(PlatformVideoController.paddedSize(1920, 1080, 16 / 9), (1920, 1080));
    expect(PlatformVideoController.paddedSize(1920, 804, null), (1920, 804));
    // kích thước chẵn
    expect(h.isEven && w2.isEven, isTrue);
  });

  test('khung đệm không vượt giới hạn texture', () {
    // phim 4K 16:9 trên điện thoại cầm dọc: 3840 × 8300 → thu nhỏ, giữ tỉ lệ màn hình
    final (w, h) = PlatformVideoController.paddedSize(3840, 2160, 1080 / 2400, maxSide: 4096);
    expect(h, 4096);
    expect(w.isEven, isTrue);
    expect((w / h - 1080 / 2400).abs(), lessThan(0.01));
    // không đệm (cùng tỉ lệ), hoặc cạnh dài là của chính phim: không thu nhỏ
    expect(PlatformVideoController.paddedSize(7680, 4320, 16 / 9, maxSide: 4096), (7680, 4320));
    expect(PlatformVideoController.paddedSize(7680, 3200, 16 / 9, maxSide: 4096).$1, 7680);
  });

  test('output of a 4K film is not larger than the screen', () {
    // 16:10 tablet, 2560 x 1600
    final padded = PlatformVideoController.paddedSize(3840, 2160, 1.6, maxSide: 4096);
    expect(PlatformVideoController.withinScreen(padded, (2560, 1600)), (2560, 1600));
    expect(PlatformVideoController.withinScreen(padded, (1600, 2560)), (2560, 1600)); // reported upright
    expect(PlatformVideoController.withinScreen((1920, 1200), (2560, 1600)), (1920, 1200)); // never enlarged
    expect(PlatformVideoController.withinScreen(padded, null), padded);
    // upright phone
    final up = PlatformVideoController.paddedSize(3840, 2160, 1080 / 2400, maxSide: 4096);
    final (w, h) = PlatformVideoController.withinScreen(up, (1080, 2400));
    expect(w <= 1082 && h <= 2402, isTrue);
  });
}
