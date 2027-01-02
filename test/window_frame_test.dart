import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:torbox_strm_player/util/fullscreen.dart';
import 'package:torbox_strm_player/util/win_windows.dart';
import 'package:torbox_strm_player/util/window_frame.dart';

class _Screen extends StatefulWidget {
  const _Screen();
  @override
  State<_Screen> createState() => _ScreenState();
}

class _ScreenState extends State<_Screen> {
  static int made = 0;
  @override
  void initState() {
    super.initState();
    made++;
  }

  @override
  Widget build(BuildContext context) => Text('cao ${MediaQuery.sizeOf(context).height.round()}');
}

void main() {
  Future<void> show(WidgetTester t, {bool? enabled}) async {
    t.view.physicalSize = const Size(1280, 800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    _ScreenState.made = 0;
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('window_manager'), (_) async => false);
    await t.pumpWidget(
      MaterialApp(builder: (_, child) => WindowFrame(enabled: enabled, child: child!), home: const _Screen()),
    );
    await t.pump();
  }

  testWidgets('the title bar takes its height from the screens, and goes away in full screen without rebuilding them', (t) async {
    addTearDown(() => FullscreenHelper.isFullscreen.value = false);
    await show(t, enabled: true);
    expect(find.text('TorBox STRM'), findsOneWidget);
    expect(find.text('cao 768'), findsOneWidget);
    expect(t.getTopLeft(find.byType(_Screen)).dy, WebWindowNative.captionHeight);
    FullscreenHelper.isFullscreen.value = true;
    await t.pump();
    expect(find.text('TorBox STRM'), findsNothing);
    expect(find.text('cao 800'), findsOneWidget);
    expect(t.getTopLeft(find.byType(_Screen)).dy, 0);
    expect(_ScreenState.made, 1);
    expect(t.takeException(), isNull);
  });

  testWidgets('elsewhere than on Windows nothing is added', (t) async {
    await show(t);
    expect(find.text('TorBox STRM'), findsNothing);
    expect(find.text('cao 800'), findsOneWidget);
  });
}
