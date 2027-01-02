import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:window_manager/window_manager.dart';

import 'fullscreen.dart';
import 'win_windows.dart';

/// Windows: the app's own title bar, in the colour of the page under it. That of Windows takes the accent colour of the
/// system and sets the page apart, like a site in a browser. windows/runner/win32_window.cpp leaves the top of the
/// window to it; the web page is placed below it ([WebWindowNative.fit]).
class WindowFrame extends StatelessWidget {
  const WindowFrame({super.key, required this.child, this.enabled});
  final Widget child;

  /// Default: on Windows.
  final bool? enabled;

  static const _colour = Color(0xFF0A0A0C); // --bg of the page

  @override
  Widget build(BuildContext context) {
    if (!(enabled ?? Platform.isWindows)) return child;
    return ValueListenableBuilder(
      valueListenable: FullscreenHelper.isFullscreen,
      child: child,
      builder: (context, full, child) {
        final media = MediaQuery.of(context);
        final bar = full ? 0.0 : WebWindowNative.captionHeight;
        return Column(
          children: [
            SizedBox(height: bar, child: full ? null : _bar()),
            Expanded(
              child: MediaQuery(
                data: media.copyWith(size: Size(media.size.width, media.size.height - bar)),
                child: child!,
              ),
            ),
          ],
        );
      },
    );
  }

  static Widget _bar() => DragToResizeArea(
    enableResizeEdges: const [ResizeEdge.top],
    resizeEdgeSize: 4,
    child: WindowCaption(
      brightness: Brightness.dark,
      backgroundColor: _colour,
      title: Row(
        children: [
          Container(
            width: 16,
            height: 16,
            decoration: BoxDecoration(color: const Color(0xFFE5242A), borderRadius: BorderRadius.circular(4)),
            child: const Icon(Icons.play_arrow_rounded, size: 13, color: Colors.white),
          ),
          const SizedBox(width: 8),
          const Text('TorBox STRM', style: TextStyle(color: Color(0xFFB9B6C3), fontSize: 12, decoration: TextDecoration.none)),
        ],
      ),
    ),
  );
}
