import 'dart:async';
import 'dart:math' show max;

import 'package:flutter/services.dart';
import 'package:iconsax_plus/iconsax_plus.dart';
import 'package:material_ui/material_ui.dart';

import '../../util/format.dart';
import '../swipe_seek.dart';

enum _Swipe { undecided, seek, other }

/// Touch gestures over the picture. Taps, pinches and vertical swipes go to the callbacks as they are; a horizontal
/// swipe moves through the film (the jump is made when the finger lifts) and a held finger plays at [holdRate].
class TouchLayer extends StatefulWidget {
  const TouchLayer({
    super.key,
    required this.position,
    required this.duration,
    required this.playing,
    required this.onSeek,
    required this.onHold,
    this.swipeSeek = true,
    this.holdSpeed = true,
    this.onTap,
    this.onDoubleTapDown,
    this.onScaleStart,
    this.onScaleUpdate,
    this.onScaleEnd,
  });

  static const holdRate = 2.0;

  final Duration Function() position;
  final Duration Function() duration;
  final bool Function() playing;
  final ValueChanged<Duration> onSeek;

  /// The finger is held down (true) / let go (false).
  final ValueChanged<bool> onHold;
  final bool swipeSeek;
  final bool holdSpeed;
  final VoidCallback? onTap;
  final GestureTapDownCallback? onDoubleTapDown;
  final GestureScaleStartCallback? onScaleStart;
  final GestureScaleUpdateCallback? onScaleUpdate;
  final GestureScaleEndCallback? onScaleEnd;

  @override
  State<TouchLayer> createState() => _TouchLayerState();
}

class _TouchLayerState extends State<TouchLayer> {
  /// Where the first finger came down: a swipe is only recognised some way from there.
  Offset? _down;

  /// Fingers on the screen, and whether there were two: what is left of a pinch is no swipe.
  int _fingers = 0;
  bool _pinched = false;
  bool _ignored = false;
  _Swipe _swipe = _Swipe.other;
  double _startX = 0;
  SwipeSeek? _seek;
  Duration? _target;
  bool _holding = false;

  @override
  void dispose() {
    if (_holding) widget.onHold(false);
    super.dispose();
  }

  void _scaleStart(ScaleStartDetails d) {
    _ignored = _pinched && d.pointerCount == 1;
    if (_ignored) return;
    widget.onScaleStart?.call(d);
    _cancelSeek();
    final size = MediaQuery.sizeOf(context);
    final at = _down ?? d.localFocalPoint;
    final duration = widget.duration();
    // the edges belong to the system: back gesture at the sides, status / navigation bars above and below
    final inside = at.dx > 24 && at.dx < size.width - 24 && at.dy > size.height * 0.08 && at.dy < size.height * 0.92;
    _swipe = widget.swipeSeek && d.pointerCount == 1 && inside && duration > Duration.zero ? _Swipe.undecided : _Swipe.other;
  }

  void _scaleUpdate(ScaleUpdateDetails d) {
    if (_ignored) return;
    if (d.pointerCount > 1) {
      _cancelSeek();
      _swipe = _Swipe.other;
    }
    if (_swipe == _Swipe.undecided) {
      final moved = d.localFocalPoint - (_down ?? d.localFocalPoint);
      if (moved.distance < 8) return;
      if (moved.dx.abs() > moved.dy.abs() * 1.3) {
        _swipe = _Swipe.seek;
        _startX = d.localFocalPoint.dx; // from here on, so that recognising the swipe does not itself move the film
        _seek = SwipeSeek(from: widget.position(), duration: widget.duration());
      } else {
        _swipe = _Swipe.other;
      }
    }
    if (_swipe != _Swipe.seek) return widget.onScaleUpdate?.call(d);
    setState(() => _target = _seek!.target(d.localFocalPoint.dx - _startX, MediaQuery.sizeOf(context).width));
  }

  void _scaleEnd(ScaleEndDetails d) {
    if (_ignored) return;
    widget.onScaleEnd?.call(d);
    final target = _target;
    final from = _seek?.from;
    _cancelSeek();
    // a second finger coming down also ends the swipe: that is a pinch, not a jump
    if (target == null || from == null || d.pointerCount > 0) return;
    if ((target - from).abs() >= const Duration(seconds: 1)) widget.onSeek(target);
  }

  void _cancelSeek() {
    _seek = null;
    if (_target != null) setState(() => _target = null);
  }

  void _hold(bool on) {
    if (on == _holding || (on && !widget.playing())) return;
    setState(() => _holding = on);
    if (on) unawaited(HapticFeedback.selectionClick());
    widget.onHold(on);
  }

  @override
  Widget build(BuildContext context) {
    final target = _target, from = _seek?.from;
    return Stack(
      fit: StackFit.expand,
      children: [
        Listener(
          onPointerDown: (e) {
            _down = e.localPosition;
            if (++_fingers == 1) _pinched = false;
            if (_fingers > 1) _pinched = true;
          },
          onPointerUp: (_) => _fingers = max(0, _fingers - 1),
          onPointerCancel: (_) => _fingers = max(0, _fingers - 1),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: widget.onTap,
            onDoubleTapDown: widget.onDoubleTapDown,
            onDoubleTap: widget.onDoubleTapDown == null ? null : () {},
            onLongPressStart: widget.holdSpeed ? (_) => _hold(true) : null,
            onLongPressEnd: widget.holdSpeed ? (_) => _hold(false) : null,
            onLongPressCancel: widget.holdSpeed ? () => _hold(false) : null,
            // One recognizer for swipes and pinches: Flutter does not combine drag and scale.
            onScaleStart: _scaleStart,
            onScaleUpdate: _scaleUpdate,
            onScaleEnd: _scaleEnd,
          ),
        ),
        if (target != null && from != null) _Pill(alignment: Alignment.center, child: _SeekText(from: from, to: target, of: widget.duration())),
        if (_holding)
          const _Pill(
            alignment: Alignment(0, -0.75),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [Text('Đang phát 2×'), SizedBox(width: 6), Icon(IconsaxPlusLinear.forward, size: 18)],
            ),
          ),
      ],
    );
  }
}

class _SeekText extends StatelessWidget {
  const _SeekText({required this.from, required this.to, required this.of});
  final Duration from, to, of;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final delta = to - from;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text('${formatDuration(to)} / ${formatDuration(of)}', style: text.titleLarge),
        Text('${delta.isNegative ? '−' : '+'}${formatDuration(delta.abs())}', style: text.bodyMedium),
      ],
    );
  }
}

class _Pill extends StatelessWidget {
  const _Pill({required this.alignment, required this.child});
  final Alignment alignment;
  final Widget child;

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: Align(
      alignment: alignment,
      child: Card(
        child: Padding(padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10), child: child),
      ),
    ),
  );
}

/// Screen locked against stray touches: a tap only shows the unlock button for a moment.
class LockLayer extends StatefulWidget {
  const LockLayer({super.key, required this.onUnlock});
  final VoidCallback onUnlock;

  @override
  State<LockLayer> createState() => _LockLayerState();
}

class _LockLayerState extends State<LockLayer> {
  bool _shown = true;
  Timer? _hide;

  @override
  void initState() {
    super.initState();
    _show();
  }

  @override
  void dispose() {
    _hide?.cancel();
    super.dispose();
  }

  void _show() {
    _hide?.cancel();
    _hide = Timer(const Duration(seconds: 3), () => setState(() => _shown = false));
    if (!_shown) setState(() => _shown = true);
  }

  @override
  Widget build(BuildContext context) => GestureDetector(
    behavior: HitTestBehavior.opaque,
    onTap: _show,
    child: !_shown
        ? const SizedBox.expand()
        : Align(
            alignment: const Alignment(0, 0.7),
            child: FilledButton.tonalIcon(
              onPressed: widget.onUnlock,
              icon: const Icon(IconsaxPlusLinear.unlock),
              label: const Text('Mở khoá màn hình'),
            ),
          ),
  );
}
