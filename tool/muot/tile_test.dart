// So từng điểm ảnh: dòng rãnh phụ đề cũ (ListTile) và bản nhẹ; đếm số phần tử.
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iconsax_plus/iconsax_plus.dart';
import 'package:material_ui/material_ui.dart';
import 'package:torbox_strm_player/theme.dart';

class OldTile extends StatelessWidget {
  const OldTile({super.key, required this.label, required this.selected, required this.onTap, this.badge});
  final String label;
  final bool selected;
  final VoidCallback onTap;
  final String? badge;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 1),
      child: ListTile(
        dense: true,
        visualDensity: VisualDensity.compact,
        minLeadingWidth: 20,
        contentPadding: const EdgeInsets.symmetric(horizontal: 12),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        tileColor: selected ? scheme.primaryContainer.withValues(alpha: 0.6) : null,
        leading: Icon(
          selected ? IconsaxPlusBold.tick_circle : IconsaxPlusLinear.record,
          size: 20,
          color: selected ? scheme.primary : null,
        ),
        title: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: text.bodyMedium),
        trailing: badge == null
            ? null
            : Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(color: scheme.surfaceContainerHighest, borderRadius: BorderRadius.circular(6)),
                child: Text(badge!, style: text.labelSmall),
              ),
        onTap: onTap,
      ),
    );
  }
}

class NewTile extends StatelessWidget {
  const NewTile({super.key, required this.label, required this.selected, required this.onTap, this.badge});
  final String label;
  final bool selected;
  final VoidCallback onTap;
  final String? badge;

  static final _shape = RoundedRectangleBorder(borderRadius: BorderRadius.circular(10));

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final Widget row = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: Row(
        children: [
          Icon(
            selected ? IconsaxPlusBold.tick_circle : IconsaxPlusLinear.record,
            size: 20,
            color: selected ? scheme.primary : scheme.onSurfaceVariant,
          ),
          const SizedBox(width: 12),
          Expanded(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: text.bodyMedium)),
          if (badge != null) ...[
            const SizedBox(width: 12),
            DecoratedBox(
              decoration: BoxDecoration(color: scheme.surfaceContainerHighest, borderRadius: BorderRadius.circular(6)),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                child: Text(badge!, style: text.labelSmall),
              ),
            ),
          ],
        ],
      ),
    );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 1),
      child: InkWell(
        customBorder: _shape,
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 40),
          child: selected ? Ink(decoration: ShapeDecoration(shape: _shape, color: scheme.primaryContainer.withValues(alpha: 0.6)), child: row) : row,
        ),
      ),
    );
  }
}

void main() {
  Future<void> fonts() async {
    for (final (f, a) in [('Rubik', 'assets/fonts/Rubik-VariableFont_wght.ttf')]) {
      await (FontLoader(f)..addFont(rootBundle.load(a))).load();
    }
    await (FontLoader('packages/iconsax_plus/IconsaxPlusLinear')..addFont(rootBundle.load('packages/iconsax_plus/fonts/IconsaxPlusLinear.ttf'))).load().catchError((Object e) => print('icon: $e'));
    await (FontLoader('packages/iconsax_plus/IconsaxPlusBold')..addFont(rootBundle.load('packages/iconsax_plus/fonts/IconsaxPlusBold.ttf'))).load().catchError((Object e) => print('icon: $e'));
  }

  Future<(Uint8List, Size, int)> shot(WidgetTester t, double scale, Widget Function(String, bool, String?) one, {bool hover = false}) async {
    final key = GlobalKey();
    await t.pumpWidget(const SizedBox());
    await t.pumpWidget(MaterialApp(
      theme: buildTheme(),
      home: Builder(builder: (context) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
        child: Material(
          child: Align(
            alignment: Alignment.topLeft,
            child: RepaintBoundary(
              key: key,
              child: SizedBox(width: 560, child: Column(mainAxisSize: MainAxisSize.min, children: [
                one('Tiếng Việt · Ban.Phat.Hanh.Rat.Dai.S01E01.1080p.WEB-DL.DDP5.1.H.264-NHOM · đúng bản', false, 'AIOStreams'),
                one('Tắt', false, null),
                one('Tiếng Anh · SRT', true, 'Trong file'),
                one('Tiếng Nhật', true, null),
                one('中文 · ไทย · 한국어', false, 'Link'),
                one('x', false, 'a'),
              ])),
            ),
          ),
        ),
      )),
    ));
    await t.pump(const Duration(seconds: 1));
    if (hover) {
      final g = await t.startGesture(t.getTopLeft(find.byKey(key)) + const Offset(200, 20));
      await t.pump(const Duration(milliseconds: 300));
      await t.pump(const Duration(milliseconds: 300));
      addTearDown(g.cancel);
    }
    var n = 0;
    void count(Element e) {
      n++;
      e.visitChildren(count);
    }

    key.currentContext!.visitChildElements(count);
    final box = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    late Uint8List bytes;
    await t.runAsync(() async {
      final img = await box.toImage(pixelRatio: 2);
      bytes = (await img.toByteData(format: ui.ImageByteFormat.rawRgba))!.buffer.asUint8List();
    });
    return (bytes, box.size, n);
  }

  testWidgets('giống từng điểm ảnh', (t) async {
    await t.runAsync(fonts);
    t.view.physicalSize = const Size(1600, 1200);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    for (final scale in [1.0, 1.3, 2.0]) {
      for (final press in [false, true]) {
        final a = await shot(t, scale, (l, s, b) => OldTile(label: l, selected: s, badge: b, onTap: () {}), hover: press);
        final b = await shot(t, scale, (l, s, b) => NewTile(label: l, selected: s, badge: b, onTap: () {}), hover: press);
        var diff = 0, worst = 0;
        if (a.$1.length == b.$1.length) {
          for (var i = 0; i < a.$1.length; i++) {
            final d = (a.$1[i] - b.$1[i]).abs();
            if (d > 0) diff++;
            if (d > worst) worst = d;
          }
        }
        print('TILE cỡ chữ $scale${press ? ' đang bấm' : ''}: ${a.$2} / ${b.$2}, khác $diff byte trên ${a.$1.length}, lệch nhất $worst, phần tử ${a.$3} → ${b.$3}');
      }
    }
  });

  testWidgets('thời gian dựng (JIT, chỉ để so)', (t) async {
    Future<double> time(Widget Function(int) one) async {
      final ms = <int>[];
      for (var r = 0; r < 30; r++) {
        await t.pumpWidget(const SizedBox());
        final sw = Stopwatch()..start();
        await t.pumpWidget(MaterialApp(theme: buildTheme(), home: Material(child: ListView(children: [for (var i = 0; i < 20; i++) one(i)]))));
        ms.add(sw.elapsedMicroseconds);
      }
      ms.sort();
      return ms[15] / 1000;
    }

    final none = await time((_) => const SizedBox(height: 42));
    final a = await time((i) => OldTile(label: 'Ban.Phat.Hanh.Rat.Dai.S01E0$i.1080p', selected: i == 2, badge: 'AIOStreams', onTap: () {}));
    final b = await time((i) => NewTile(label: 'Ban.Phat.Hanh.Rat.Dai.S01E0$i.1080p', selected: i == 2, badge: 'AIOStreams', onTap: () {}));
    print('TILE dựng 20 dòng: trống $none ms, cũ $a ms, nhẹ $b ms');
  });
}
