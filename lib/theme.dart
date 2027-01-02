import 'package:material_ui/material_ui.dart';

/// Dark Material 3 look modelled on Fladder: Rubik, tonal surfaces, rounded cards.
ThemeData buildTheme() {
  final scheme = ColorScheme.fromSeed(
    seedColor: const Color(0xFF6E56CF),
    brightness: Brightness.dark,
    surface: const Color(0xFF121016),
  );
  final base = ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    fontFamily: 'Be Vietnam Pro',
    scaffoldBackgroundColor: scheme.surface,
  );
  return base.copyWith(
    cardTheme: CardThemeData(
      color: scheme.surfaceContainerHigh.withValues(alpha: 0.85),
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
    ),
    tooltipTheme: TooltipThemeData(
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.95),
        borderRadius: BorderRadius.circular(8),
      ),
      textStyle: base.textTheme.labelLarge?.copyWith(color: scheme.onSurface),
      waitDuration: const Duration(milliseconds: 400),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: scheme.surfaceContainerLow,
      showDragHandle: true,
      constraints: const BoxConstraints(maxWidth: 640),
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
    ),
    snackBarTheme: const SnackBarThemeData(behavior: SnackBarBehavior.floating),
  );
}

bool _warm = false;

/// Lays out a line in each text style of the player's sheets, one at a time. The first text in a weight of Rubik has to
/// make that cut of the font, and the first Vietnamese letter that Rubik lacks has to find another one: done here, the
/// first sheet that opens does not wait for it.
Future<void> warmUpText(TextTheme t) async {
  if (_warm) return;
  _warm = true;
  for (final style in [t.bodyMedium, t.labelLarge, t.titleMedium, t.labelSmall, t.bodySmall, t.bodyLarge, t.titleSmall, t.titleLarge]) {
    // (a task of the scheduler at idle priority would spin for as long as anything on the screen moves)
    await Future<void>.delayed(const Duration(milliseconds: 60));
    TextPainter(
        text: TextSpan(text: 'Tiếng Việt ơưạảầẩẫậắằẳẵặẹẻẽềểễếệỉịọỏồổỗốộờởỡớợụủừửữứựỳỷỹỵ +0123456789', style: style),
        textDirection: TextDirection.ltr,
      )
      ..layout()
      ..dispose();
  }
}
