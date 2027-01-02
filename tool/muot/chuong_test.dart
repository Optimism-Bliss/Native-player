import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:torbox_strm_player/player/widgets/progress_bar.dart';
import 'package:torbox_strm_player/theme.dart';

void main() {
  testWidgets('ảnh vạch chương', (t) async {
    await t.runAsync(() async {
      await (FontLoader('Rubik')..addFont(rootBundle.load('assets/fonts/Rubik-VariableFont_wght.ttf'))).load();
    });
    t.view.physicalSize = const Size(1200, 420);
    t.view.devicePixelRatio = 1;
    final key = GlobalKey();
    final it = [
      for (final (m, n) in [(0, 'Logo'), (2, 'Main titles'), (9, 'The river'), (21, 'Market'), (22, 'Two brothers'), (40, ''), (58, 'Storm'), (59, 'Flood'), (60, 'After'), (83, 'A very long chapter name that does not fit in the bubble at all, no matter what'), (104, 'End credits')])
        (title: n, start: Duration(minutes: m)),
    ];
    Widget bar(int pos) => PlayerProgressBar(position: Duration(minutes: pos), duration: const Duration(minutes: 110), buffer: Duration(minutes: pos + 12), buffering: false, onSeek: (_) {}, chapters: it);
    await t.pumpWidget(RepaintBoundary(
      key: key,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: buildTheme(),
        home: Scaffold(
          backgroundColor: const Color(0xFF777777),
          body: Padding(
            padding: const EdgeInsets.all(30),
            child: Column(children: [for (final p in [35, 70, 90]) ...[const SizedBox(height: 60), ColoredBox(color: const Color(0xB0000000), child: bar(p))]]),
          ),
        ),
      ),
    ));
    final dir = Directory(Platform.environment['SHOTS'] ?? 'shots')..createSync(recursive: true);
    final r = [for (var i = 0; i < 3; i++) t.getRect(find.byType(PlayerProgressBar).at(i))];
    final m = await t.createGesture(kind: ui.PointerDeviceKind.mouse);
    await m.addPointer(location: r[0].center);
    for (final (i, f) in [0.12, 0.8, 0.45].indexed) {
      await m.moveTo(Offset(r[i].left + r[i].width * f, r[i].center.dy));
      await t.pump();
      await t.pump(const Duration(milliseconds: 300));
      await t.runAsync(() async {
        final img = await (key.currentContext!.findRenderObject()! as RenderRepaintBoundary).toImage();
        File('${dir.path}/chuong-$i.png').writeAsBytesSync((await img.toByteData(format: ui.ImageByteFormat.png))!.buffer.asUint8List());
      });
    }
  });
}
