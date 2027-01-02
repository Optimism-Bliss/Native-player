import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:media_kit_video/src/video_controller/android_video_controller/real.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:torbox_strm_player/bridge.dart';
import 'package:torbox_strm_player/player/picture_session.dart';
import 'package:torbox_strm_player/player/picture_tuning.dart';
import 'package:torbox_strm_player/player/playback_controller.dart';
import 'package:torbox_strm_player/player/player_settings.dart';

class _State extends PlatformPlayer {
  _State() : super(configuration: const PlayerConfiguration());
}

/// mpv, as far as the size of its output goes.
class _Mpv extends Fake implements NativePlayer {
  final _base = _State();
  final written = <(String, String)>[];
  int seeks = 0;

  @override
  PlayerConfiguration get configuration => _base.configuration;
  @override
  PlayerState get state => _base.state;
  @override
  PlayerStream get stream => _base.stream;
  @override
  Future<int> get handle async => 7;

  @override
  Future<void> setProperty(String property, String value, {bool waitForInitialization = true, bool direct = false}) async =>
      written.add((property, value));
  @override
  Future<String> getProperty(String property, {bool waitForInitialization = true}) async => 'bilinear';
  @override
  Future<void> command(List<String> command, {bool waitForInitialization = true}) async {}
  @override
  Future<void> seek(Duration duration, {bool synchronized = true}) async => seeks++;

  void film(int w, int h) => _base.videoParamsController.add(VideoParams(w: w, h: h, dw: w, dh: h, rotate: 0));
}

class _Video extends Fake implements VideoController {
  final sizes = <(int, int)?>[];
  @override
  Future<void> setOutputSize((int, int)? size) async {
    if (sizes.isEmpty || sizes.last != size) sizes.add(size); // the same size again is nothing to do
  }
}

class _Session extends Fake implements PlaybackController {
  _Session(this.player);
  @override
  final Player player;
  @override
  final _Video video = _Video();
  @override
  final PlayRequest request = const PlayRequest(queue: [], index: 0, start: Duration.zero, group: 'tv:1');
  @override
  Future<void> useColours(bool on) async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Mpv mpv;
  late Player player;
  final surfaces = <String>[];

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    surfaces.clear();
    mpv = _Mpv();
    player = Player(platformPlayer: mpv);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('com.alexmercerind/media_kit_video'),
      (call) async {
        final a = call.arguments as Map;
        surfaces.add('${a['width']}x${a['height']}${a['keepSurface'] == 'true' ? '' : ' mới'}');
        return null;
      },
    );
  });

  Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 220));

  group('Android', () {
    /// A tablet of 2560 × 1600 with the surface made before the film is opened.
    Future<AndroidVideoController> tablet() async {
      final c = AndroidVideoController.detached(player, const VideoControllerConfiguration(vo: 'gpu'));
      c.rect.value = const Rect.fromLTWH(0, 0, 2560, 1600);
      c.wid.value = 1;
      await settle();
      mpv.written.clear();
      return c;
    }

    test('phim nhỏ vẫn vẽ ở cỡ màn hình, không phải đổi cỡ lúc mở phim', () async {
      final c = await tablet();
      await c.setPadAspect(1.6);
      await c.setOutputSize((2560, 1600));
      for (final (w, h) in [(1280, 720), (1920, 1080), (1920, 804), (3840, 2160)]) {
        mpv.film(w, h);
        await settle();
        expect(c.rect.value!.size, const Size(2560, 1600), reason: '$w x $h');
      }
      expect(surfaces, isEmpty);
      expect(mpv.written, isEmpty);
    });

    test('xoay máy, đổi cỡ vùng xem: đổi ngay trên mặt vẽ đang có', () async {
      final c = await tablet();
      await c.setPadAspect(1.6);
      await c.setOutputSize((2560, 1600));
      mpv.film(1280, 720);
      await settle();
      await c.setPadAspect(0.63);
      await c.setOutputSize((1600, 2560));
      await settle();
      expect(surfaces, ['1600x2560']);
      expect(mpv.written, [('android-surface-size', '1600x2560')]);
      expect(mpv.seeks, 1); // paused: the still frame is drawn again, once
    });

    test('cửa sổ nhỏ: theo cỡ phim như trước, mở lại thì về cỡ màn hình', () async {
      final c = await tablet();
      await c.setPadAspect(1.6);
      await c.setOutputSize((2560, 1600));
      mpv.film(1280, 720);
      await settle();
      await Future.wait([c.setOutputSize(null), c.setPadAspect(16 / 9)]);
      await settle();
      await Future.wait([c.setPadAspect(1.6), c.setOutputSize((2560, 1600))]);
      await settle();
      // one resize each way, whichever is set first, and never a new surface: that reopens the decoder
      expect(surfaces, ['1280x720', '2560x1600']);
      expect(c.rect.value!.size, const Size(2560, 1600));
    });
  });

  group('phiên xem phim', () {
    test('đúng từng điểm ảnh của vùng xem, cỡ lẻ cũng vậy; trống = theo phim', () {
      expect(PictureSession.outputSize(const Size(2560, 1440)), (2560, 1440));
      expect(PictureSession.outputSize(const Size(1515, 720)), (1515, 720));
      expect(PictureSession.outputSize(const Size(1366.0001, 766.9999)), (1366, 767));
      expect(PictureSession.outputSize(Size.zero), isNull);
    });

    test('cửa sổ nhỏ: chờ trang đổi cỡ xong rồi mới đổi cỡ vẽ', () async {
      final c = _Session(player);
      final s = PictureSession(c);
      const full = Size(1600, 720), window = Size(394, 222);
      s.place(full, small: false);
      s.place(full, small: true); // announced, not laid out yet
      await settle();
      expect(c.video.sizes, [(1600, 720)]);
      s.place(window, small: true);
      s.place(const Size(500, 281), small: true); // pinched
      await settle();
      s.place(const Size(500, 281), small: false); // the end of it, announced
      s.place(Size.zero, small: false);
      s.place(full, small: false);
      await settle();
      expect(c.video.sizes, [(1600, 720), null, (1600, 720)]);
      s.dispose();
    });

    test('không bật làm nét thì mpv vẫn vẽ ở cỡ màn hình, đóng phim không đổi lại', () async {
      PlayerSettings.sharpen = Sharpen.off;
      final c = _Session(player);
      final s = PictureSession(c);
      await settle();
      expect(c.video.sizes, isEmpty); // not known yet: leave it alone
      s.box(const Size(2560, 1440));
      await settle();
      expect(c.video.sizes, [(2560, 1440)]);
      expect(mpv.written.where((p) => p.$1 == 'scale'), isEmpty);
      s.dispose();
      await settle();
      expect(c.video.sizes, [(2560, 1440)]);
    });
  });
}
