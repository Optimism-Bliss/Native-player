import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';

import 'package:material_ui/material_ui.dart';

import '../../util/format.dart';
import '../skip_marks.dart' show Chapter;

/// Seek bar in the style of Fladder's VideoProgressBar: thick rounded track,
/// buffered range, gap around a pill-shaped thumb that grows on hover/drag and
/// a time bubble while hovering or dragging. With a TV remote it takes focus:
/// ◀ ▶ move a preview position (faster while held), OK or a short pause seeks.
/// The track is cut where a chapter starts, and the bubble names the chapter.
class PlayerProgressBar extends StatefulWidget {
  const PlayerProgressBar({
    super.key,
    required this.position,
    required this.duration,
    required this.buffer,
    required this.buffering,
    required this.onSeek,
    this.onInteraction,
    this.chapters = const [],
  });

  final Duration position;
  final Duration duration;
  final Duration buffer;
  final bool buffering;
  final ValueChanged<Duration> onSeek;
  final VoidCallback? onInteraction;
  final List<Chapter> chapters;

  /// Where the track is cut, for a bar of [width]. A film with a chapter every few pixels would turn it into a comb: one
  /// that starts less than [apart] from the last cut, or from an end, gets none.
  @visibleForTesting
  static List<double> cuts(List<Chapter> chapters, Duration duration, double width) {
    const apart = 12.0;
    final out = <double>[];
    if (duration <= Duration.zero) return out;
    var last = 0.0;
    for (final c in chapters) {
      final x = c.start.inMilliseconds / duration.inMilliseconds * width;
      if (x - last < apart || x > width - apart) continue;
      out.add(last = x);
    }
    return out;
  }

  @override
  State<PlayerProgressBar> createState() => _PlayerProgressBarState();
}

class _PlayerProgressBarState extends State<PlayerProgressBar> {
  double? _hoverFraction;
  double? _dragFraction;
  bool _focused = false;
  Timer? _commit;
  int _held = 0;

  @override
  void dispose() {
    _commit?.cancel();
    super.dispose();
  }

  void _seekToPreview() {
    _commit?.cancel();
    final f = _dragFraction;
    if (f == null) return;
    setState(() => _dragFraction = null);
    widget.onSeek(_at(f));
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent e) {
    if (widget.duration <= Duration.zero) return KeyEventResult.ignored;
    final k = e.logicalKey;
    if (e is KeyUpEvent) {
      if (k == LogicalKeyboardKey.arrowLeft || k == LogicalKeyboardKey.arrowRight) _held = 0;
      return KeyEventResult.ignored;
    }
    if (k == LogicalKeyboardKey.select || k == LogicalKeyboardKey.enter || k == LogicalKeyboardKey.numpadEnter) {
      if (e is KeyDownEvent) _seekToPreview();
      return _dragFraction == null ? KeyEventResult.ignored : KeyEventResult.handled;
    }
    final dir = k == LogicalKeyboardKey.arrowRight
        ? 1
        : k == LogicalKeyboardKey.arrowLeft
        ? -1
        : 0;
    if (dir == 0) return KeyEventResult.ignored; // ▲ ▼ move to the buttons
    widget.onInteraction?.call();
    _held = e is KeyRepeatEvent ? _held + 1 : 0;
    // held down: 10 s steps, then 30 s, then 1 min
    final step = _held > 15
        ? 60
        : _held > 5
        ? 30
        : 10;
    final total = widget.duration.inMilliseconds;
    final from = _dragFraction ?? _fraction(widget.position);
    setState(() => _dragFraction = (from + dir * step * 1000 / total).clamp(0.0, 1.0));
    _commit?.cancel();
    _commit = Timer(const Duration(milliseconds: 700), () {
      if (mounted && _held == 0) _seekToPreview();
    });
    return KeyEventResult.handled;
  }

  double _fraction(Duration d) {
    final total = widget.duration.inMilliseconds;
    if (total <= 0) return 0;
    return (d.inMilliseconds / total).clamp(0.0, 1.0);
  }

  Duration _at(double fraction) => Duration(milliseconds: (widget.duration.inMilliseconds * fraction).round());

  /// Name of the chapter at [t], null when it has none.
  String? _chapterAt(Duration t) {
    String? name;
    for (final c in widget.chapters) {
      if (c.start > t) break;
      name = c.title.trim();
    }
    return name == null || name.isEmpty ? null : name;
  }

  /// Time, and the name of the chapter, over the place they belong to.
  Widget _bubble(BuildContext context, double fraction, double width) {
    final at = _at(fraction), name = _chapterAt(at);
    final style = Theme.of(context).textTheme.labelLarge;
    final text = name == null ? formatDuration(at) : '${formatDuration(at)} · $name';
    var size = 72.0;
    if (name != null) {
      final measure = TextPainter(
        text: TextSpan(text: text, style: style),
        textDirection: TextDirection.ltr,
        textScaler: MediaQuery.textScalerOf(context),
        maxLines: 1,
      )..layout();
      size = math.min(math.max(size, measure.width + 20), math.min(width, 340));
      measure.dispose();
    }
    final scheme = Theme.of(context).colorScheme;
    return Positioned(
      left: (fraction * width - size / 2).clamp(0.0, math.max(0.0, width - size)),
      bottom: 30,
      child: IgnorePointer(
        child: Container(
          width: size,
          padding: EdgeInsets.symmetric(horizontal: name == null ? 0 : 9, vertical: 4),
          decoration: BoxDecoration(
            color: scheme.surfaceContainerHighest.withValues(alpha: 0.95),
            borderRadius: BorderRadius.circular(8),
          ),
          alignment: Alignment.center,
          child: Text(text, style: style, maxLines: 1, overflow: TextOverflow.ellipsis),
        ),
      ),
    );
  }

  double _toFraction(double dx, double width) => width <= 0 ? 0 : (dx / width).clamp(0.0, 1.0);

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final seekable = widget.duration > Duration.zero;
    final bar = LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final active = _dragFraction != null || _hoverFraction != null || _focused;
        final shown = _dragFraction ?? _fraction(widget.position);
        final bubbleFraction = _dragFraction ?? _hoverFraction ?? (_focused ? _fraction(widget.position) : null);
        return Focus(
          canRequestFocus: seekable,
          onFocusChange: (f) {
            setState(() => _focused = f);
            if (!f) _seekToPreview();
          },
          onKeyEvent: _onKey,
          child: MouseRegion(
            cursor: seekable ? SystemMouseCursors.click : MouseCursor.defer,
            onHover: seekable ? (e) => setState(() => _hoverFraction = _toFraction(e.localPosition.dx, width)) : null,
            onExit: (_) => setState(() => _hoverFraction = null),
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onHorizontalDragStart: seekable
                  ? (d) {
                      widget.onInteraction?.call();
                      setState(() => _dragFraction = _toFraction(d.localPosition.dx, width));
                    }
                  : null,
              onHorizontalDragUpdate: seekable
                  ? (d) {
                      widget.onInteraction?.call();
                      setState(() => _dragFraction = _toFraction(d.localPosition.dx, width));
                    }
                  : null,
              onHorizontalDragEnd: seekable
                  ? (_) {
                      final f = _dragFraction;
                      setState(() => _dragFraction = null);
                      if (f != null) widget.onSeek(_at(f));
                    }
                  : null,
              onTapUp: seekable
                  ? (d) {
                      widget.onInteraction?.call();
                      widget.onSeek(_at(_toFraction(d.localPosition.dx, width)));
                    }
                  : null,
              child: SizedBox(
                height: 28,
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    Positioned.fill(
                      child: TweenAnimationBuilder<double>(
                        tween: Tween(end: active ? 1 : 0),
                        duration: const Duration(milliseconds: 125),
                        builder: (context, grow, _) => CustomPaint(
                          painter: _TrackPainter(
                            position: shown,
                            buffer: _fraction(widget.buffer),
                            hover: _hoverFraction,
                            grow: grow,
                            chapters: widget.chapters,
                            duration: widget.duration,
                            active: scheme.primary,
                            bufferColor: scheme.primary.withValues(alpha: 0.45),
                            inactive: scheme.onSurface.withValues(alpha: 0.22),
                            thumb: Color.lerp(scheme.primary, scheme.onSurface, grow)!,
                          ),
                        ),
                      ),
                    ),
                    if (widget.buffering)
                      Positioned.fill(
                        child: Center(
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(100),
                            child: const LinearProgressIndicator(minHeight: 6, backgroundColor: Colors.transparent),
                          ),
                        ),
                      ),
                    if (bubbleFraction != null && seekable) _bubble(context, bubbleFraction, width),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
    // hovering and dragging redraw the bar with every move of the pointer, and nothing around it
    return RepaintBoundary(child: bar);
  }
}

class _TrackPainter extends CustomPainter {
  _TrackPainter({
    required this.position,
    required this.buffer,
    required this.hover,
    required this.grow,
    required this.chapters,
    required this.duration,
    required this.active,
    required this.bufferColor,
    required this.inactive,
    required this.thumb,
  });

  final double position;
  final double buffer;
  final double? hover;
  final double grow;
  final List<Chapter> chapters;
  final Duration duration;
  final Color active;
  final Color bufferColor;
  final Color inactive;
  final Color thumb;

  static const trackHeight = 6.0;
  static const gap = 5.0;
  static const thumbWidth = 5.0;

  @override
  void paint(Canvas canvas, Size size) {
    final cy = size.height / 2;
    final x = position * size.width;
    final radius = const Radius.circular(trackHeight / 2);
    void bar(double from, double to, Color color) {
      if (to - from <= 0.5) return;
      canvas.drawRRect(
        RRect.fromLTRBR(from, cy - trackHeight / 2, to, cy + trackHeight / 2, radius),
        Paint()..color = color,
      );
    }

    final leftEnd = math.max(0.0, x - gap);
    final rightStart = math.min(size.width, x + gap);
    bar(0, leftEnd, active);
    bar(rightStart, size.width, inactive);
    final bufferEnd = buffer * size.width;
    if (bufferEnd > rightStart) bar(rightStart, bufferEnd, bufferColor);

    for (final cut in PlayerProgressBar.cuts(chapters, duration, size.width)) {
      // (drawn over the track: cutting the bars themselves would give every piece round ends)
      canvas.drawRect(Rect.fromLTWH(cut - 1, cy - trackHeight / 2, 2, trackHeight), Paint()..color = const Color(0xD9000000));
    }

    final h = trackHeight + (trackHeight * 2.5) * grow;
    canvas.drawRRect(
      RRect.fromLTRBR(x - thumbWidth / 2, cy - h / 2, x + thumbWidth / 2, cy + h / 2, const Radius.circular(8)),
      Paint()..color = thumb,
    );
    final hv = hover;
    if (hv != null) {
      final hx = hv * size.width;
      canvas.drawRRect(
        RRect.fromLTRBR(hx - 1, cy - trackHeight, hx + 1, cy + trackHeight, const Radius.circular(1)),
        Paint()..color = thumb.withValues(alpha: 0.6),
      );
    }
  }

  @override
  bool shouldRepaint(_TrackPainter old) =>
      old.position != position ||
      old.buffer != buffer ||
      old.hover != hover ||
      old.grow != grow ||
      old.thumb != thumb ||
      old.chapters != chapters ||
      old.duration != duration;
}
