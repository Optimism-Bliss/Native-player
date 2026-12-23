import 'package:flutter_test/flutter_test.dart';
import 'package:torbox_strm_player/download/downloads.dart';

void main() {
  test('iOS: thư mục app đổi sau khi cập nhật, phim đã tải vẫn tìm thấy', () {
    const old = '/var/mobile/Containers/Data/Application/AAAA/Documents/TorBoxSTRM-downloads';
    const now = '/var/mobile/Containers/Data/Application/BBBB/Documents/TorBoxSTRM-downloads';
    expect(Downloads.inFolder('$old/Phim hay (2).mkv', now), '$now/Phim hay (2).mkv');
    expect(Downloads.inFolder('$now/Phim hay.mkv', now), '$now/Phim hay.mkv');
    expect(Downloads.inFolder('', now), '');
  });
}
