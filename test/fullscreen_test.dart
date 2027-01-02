import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:torbox_strm_player/util/fullscreen.dart';

/// A film leaves the window while its size changes: for a few frames, not for a fixed time.
void main() {
  /// Goes full screen in a window that does [then] about it; the milliseconds until the film may come back.
  Future<int> resize(WidgetTester t, void Function() then) async {
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('window_manager'), (call) async {
      if (call.method == 'setFullScreen') then();
      return null;
    });
    t.view.physicalSize = const Size(1280, 720);
    addTearDown(t.view.reset);
    await t.pumpWidget(const SizedBox());
    var back = false, ms = 0;
    FullscreenHelper.resize(true).then((_) => back = true);
    await t.idle();
    while (!back && ms < 1000) {
      await t.pump(const Duration(milliseconds: 16));
      ms += 16;
    }
    FullscreenHelper.isFullscreen.value = false;
    return ms;
  }

  testWidgets('two frames at the new size', (t) async {
    expect(await resize(t, () => t.view.physicalSize = const Size(1920, 1080)), lessThan(70));
  });

  testWidgets('a size that is still changing is waited for', (t) async {
    final ms = await resize(t, () {
      for (var i = 1; i <= 5; i++) {
        Future<void>.delayed(Duration(milliseconds: i * 16), () => t.view.physicalSize = Size(1280.0 + i * 100, 720));
      }
    });
    expect(ms, inInclusiveRange(96, 180));
  });

  testWidgets('a window that keeps its size: a quarter of a second', (t) async {
    expect(await resize(t, () {}), inInclusiveRange(240, 360));
  });
}
