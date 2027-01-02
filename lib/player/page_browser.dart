import 'package:flutter/widgets.dart';

import '../bridge.dart';

/// The web page opened inside the player window to pick a film: everything the page can do (home, library, search,
/// explore, a film's own page), and ▶ there hands the film to whoever asked instead of opening a player.
/// Windows, where the page is a native window placed inside the app's one (WebWindowNative): one page, so one pick at a
/// time.
abstract class PageBrowser {
  /// The page is loaded and can be shown over part of the window.
  bool get available;

  /// Starts a pick; [what] tells the viewer what the film is for ("ô 2"). [onPicked] is called for every ▶ until [end].
  void begin(String what, void Function(PlayRequest request) onPicked);

  /// Puts the page over [r] (physical pixels of the window); null = it steps aside while the pick goes on. Called
  /// whenever the place may have changed.
  void place(Rect? r);

  /// The page steps aside again.
  void end();
}

/// Keeps the page over this widget's own place while it is on screen.
class PageSlot extends StatefulWidget {
  const PageSlot({super.key, required this.browser});
  final PageBrowser browser;

  @override
  State<PageSlot> createState() => _PageSlotState();
}

class _PageSlotState extends State<PageSlot> {
  Rect? _last;

  void _follow() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final box = context.findRenderObject();
      if (box is! RenderBox || !box.hasSize) return;
      final ratio = MediaQuery.devicePixelRatioOf(context);
      final at = box.localToGlobal(Offset.zero) * ratio;
      final r = at & (box.size * ratio);
      if (r == _last || r.isEmpty) return;
      _last = r;
      widget.browser.place(r);
    });
  }

  @override
  void dispose() {
    widget.browser.place(null);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // the window's size and scale
    MediaQuery.sizeOf(context);
    return LayoutBuilder(
      builder: (context, _) {
        _follow();
        return const SizedBox.expand();
      },
    );
  }
}
