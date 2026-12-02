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
}
