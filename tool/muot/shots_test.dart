// Chụp các màn ở trạng thái cố định, để so bản gốc và bản mới từng điểm ảnh (SHOTS = thư mục ra).
// ignore_for_file: invalid_use_of_protected_member
import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:torbox_strm_player/bridge.dart';
import 'package:torbox_strm_player/cast/dlna/device.dart';
import 'package:torbox_strm_player/cast/dlna/session.dart';
import 'package:torbox_strm_player/cast/dlna_ui.dart';
import 'package:torbox_strm_player/player/hdr/hdr_service.dart';
import 'package:torbox_strm_player/player/multi_view_screen.dart';
import 'package:torbox_strm_player/player/page_link.dart';
import 'package:torbox_strm_player/player/playback_controller.dart';
import 'package:torbox_strm_player/player/player_host.dart';
import 'package:torbox_strm_player/player/player_screen.dart';
import 'package:torbox_strm_player/player/widgets/subtitle_style_sheet.dart';
import 'package:torbox_strm_player/player/widgets/track_sheets.dart';
import 'package:torbox_strm_player/theme.dart';

class FakePlayer extends PlatformPlayer {
  FakePlayer() : super(configuration: const PlayerConfiguration());
  @override
  Future<void> open(Playable playable, {bool play = true}) async => state = state.copyWith(playing: play, position: const Duration(minutes: 7), duration: const Duration(hours: 1));
  @override
  Future<void> setVolume(double volume) async {}
}

final root = GlobalKey();
final nav = GlobalKey<NavigatorState>();

Future<void> save(WidgetTester t, String name) async {
  final dir = Directory(Platform.environment['SHOTS'] ?? 'shots')..createSync(recursive: true);
  final box = root.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  await t.runAsync(() async {
    final img = await box.toImage(pixelRatio: 1);
    final b = await img.toByteData(format: ui.ImageByteFormat.png);
    File('${dir.path}/$name.png').writeAsBytesSync(b!.buffer.asUint8List());
    final raw = await img.toByteData();
    File('${dir.path}/$name.${img.width}.rgba').writeAsBytesSync(raw!.buffer.asUint8List());
  });
}

Widget app(Widget home) => RepaintBoundary(key: root, child: MaterialApp(navigatorKey: nav, debugShowCheckedModeBanner: false, theme: buildTheme(), home: home));

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    for (final (f, a) in [
      ('Rubik', 'assets/fonts/Rubik-VariableFont_wght.ttf'),
      ('packages/iconsax_plus/IconsaxPlusLinear', 'packages/iconsax_plus/fonts/IconsaxPlusLinear.ttf'),
      ('packages/iconsax_plus/IconsaxPlusBold', 'packages/iconsax_plus/fonts/IconsaxPlusBold.ttf'),
    ]) {
      await (FontLoader(f)..addFont(rootBundle.load(a))).load();
    }
  });

  void view(WidgetTester t, Size s) {
    t.view.physicalSize = s;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
  }

  void channels(WidgetTester t) {
    SharedPreferences.setMockInitialValues({});
    HdrService.resetForTest();
    PlaybackController.resetForTest();
    for (final c in ['torboxstrm/media3', 'torboxstrm/hdr', 'window_manager']) {
      t.binding.defaultBinaryMessenger.setMockMethodCallHandler(MethodChannel(c), (call) async => call.method == 'create' ? true : null);
    }
  }

  Map<String, Object?> state(int ms, {bool playing = true}) => {
    'position': ms, 'duration': 7265000, 'buffered': ms + 600000, 'playing': playing, 'buffering': false, 'ended': false, 'width': 3840, 'height': 2160,
    'audio': [{'id': '1:0', 'language': 'vi', 'codec': 'aac', 'channels': 6, 'selected': true}, {'id': '1:1', 'language': 'en', 'codec': 'eac3', 'channels': 6}],
    'subs': [{'id': '2:0', 'language': 'vi', 'title': 'Full', 'codec': 'subrip', 'selected': true}, {'id': '2:1', 'language': 'en', 'codec': 'ass'}],
    'video': [{'id': '0:0', 'codec': 'hevc', 'width': 3840, 'height': 2160, 'selected': true}],
  };

  for (final (name, size) in [('may', const Size(1700, 960)), ('ngang', const Size(900, 400)), ('doc', const Size(420, 860))]) {
    testWidgets('màn phát $name', (t) async {
      channels(t);
      view(t, size);
      PlayerHost.shared = await PlayerHost.createMedia3();
      final remote = PlayerRemote();
      final incoming = StreamController<Object>.broadcast();
      await t.pumpWidget(app(PlayerScreen(
        request: PlayRequest(queue: [for (var i = 1; i < 4; i++) QueueItem(key: 'film-aaaa$i', url: Uri.parse('https://s.example/s/a$i.mkv'), title: 'Phim hay lắm · Tập $i')], index: 1, start: Duration.zero),
        page: PageLink(incoming: incoming.stream, send: (_) async {}),
        remote: remote,
        onProgress: (_, _, _) {},
        onClosed: (_) {},
      )));
      for (var i = 0; i < 10; i++) {
        await t.pump(const Duration(milliseconds: 20));
      }
      Future<void> tell(Map<String, Object?> s) => t.binding.defaultBinaryMessenger.handlePlatformMessage(
        'torboxstrm/media3', const StandardMethodCodec().encodeMethodCall(MethodCall('state', s)), (_) {});
      await tell(state(100000));
      await t.pump(const Duration(milliseconds: 100));
      await tell(state(2345678));
      await t.pump(const Duration(milliseconds: 500));
      await save(t, '$name-hien');
      await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await t.pump();
      await t.pump(const Duration(milliseconds: 300));
      await save(t, '$name-tua');
      await tell(state(2345678));
      await t.pump(const Duration(seconds: 5));
      await t.pump(const Duration(milliseconds: 150));
      await save(t, '$name-dang-mo');
      await t.pump(const Duration(seconds: 2));
      await save(t, '$name-an');
      final c = remote.controller!;
      incoming.add(SubtitleList(key: c.current.key, translateTarget: 'vi', languages: const ['vi'], list: [
        for (var i = 0; i < 30; i++)
          ServerSubtitle(id: 's$i', label: 'Ban.Phat.Hanh.S01E0$i.1080p.WEB-DL', language: i.isEven ? 'vi' : 'en', source: ['addon', 'aiostreams', 'upload'][i % 3]),
      ]));
      await t.pump();
      unawaited(showSubtitleSheet(nav.currentState!.overlay!.context, c));
      await t.pump();
      await t.pump(const Duration(milliseconds: 600));
      await save(t, '$name-phu-de');
      await t.drag(find.byType(ListView).last, const Offset(0, -2000));
      await t.pump(const Duration(seconds: 1));
      await save(t, '$name-phu-de-cuoi');
      nav.currentState!.pop();
      await t.pump(const Duration(seconds: 1));
      unawaited(showAudioSheet(nav.currentState!.overlay!.context, c.player, c.active));
      await t.pump();
      await t.pump(const Duration(milliseconds: 600));
      await save(t, '$name-tieng');
      nav.currentState!.pop();
      await t.pump(const Duration(seconds: 1));
      unawaited(showSubtitleStyleSheet(nav.currentState!.overlay!.context, null));
      await t.pump();
      await t.pump(const Duration(milliseconds: 600));
      await save(t, '$name-kieu-chu');
      nav.currentState!.pop();
      await t.pump(const Duration(seconds: 1));
      await t.pumpWidget(const SizedBox());
      await t.pump(const Duration(minutes: 1));
    });
  }

  testWidgets('xem nhiều ô', (t) async {
    channels(t);
    view(t, const Size(1700, 960));
    MultiViewScreen.testPlayer = () => Player(platformPlayer: FakePlayer());
    await t.pumpWidget(app(MultiViewScreen(
      items: [for (var i = 0; i < 4; i++) QueueItem(key: 'film-$i-aaaa', url: Uri.parse('https://s.example/s/$i'), title: 'Phim $i')],
      onProgress: (_, _, _) {},
      onClosed: (_) {},
    )));
    await t.pump(const Duration(milliseconds: 1100));
    await t.pump(const Duration(milliseconds: 1100));
    await save(t, 'o-khong-chuot');
    final g = await t.createGesture(kind: ui.PointerDeviceKind.mouse);
    await g.addPointer(location: const Offset(300, 200));
    await g.moveTo(const Offset(310, 200));
    await t.pump(const Duration(milliseconds: 1100));
    await t.pump(const Duration(milliseconds: 1100));
    await save(t, 'o-co-chuot');
    await t.pumpWidget(const SizedBox());
    MultiViewScreen.testPlayer = null;
    await t.pump(const Duration(minutes: 1));
  });

  testWidgets('remote DLNA', (t) async {
    view(t, const Size(500, 900));
    final s = DlnaSession(
      DlnaRenderer(udn: 'x', name: 'TV phòng khách', location: Uri.parse('http://10.9.9.9/d.xml'), avTransport: Uri.parse('http://10.9.9.9/av')),
      DlnaMedia(key: 'k', url: Uri.parse('https://s.example/s/a.mkv'), title: 'Phim hay lắm'),
    );
    s.status.value = const DlnaStatus(state: 'PLAYING', position: Duration(minutes: 12, seconds: 34), duration: Duration(hours: 1, minutes: 50), path: DlnaPath.direct);
    await t.pumpWidget(app(DlnaRemoteScreen(session: s)));
    await t.pump(const Duration(seconds: 1));
    await save(t, 'dlna');
    await t.pumpWidget(const SizedBox());
  });
}
