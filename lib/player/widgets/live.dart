import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:media_kit/media_kit.dart';

/// Gives [builder] a listenable that tells when the film has moved on. The player says so with every picture, up to 60
/// times a second: what hangs on it is a [Live], not the whole panel. Silent while [shown] is false: nobody sees the
/// controls then, and a frame drawn for them costs as much as one that is seen.
class FilmClock extends StatefulWidget {
  const FilmClock({super.key, required this.player, this.shown, this.also, required this.builder});
  final Player player;

  /// null = as long as it is there.
  final ValueListenable<bool>? shown;

  /// Something else whose changes are to be told.
  final Listenable? also;
  final Widget Function(BuildContext context, Listenable clock) builder;

  @override
  State<FilmClock> createState() => _FilmClockState();
}

class _FilmClockState extends State<FilmClock> {
  final _clock = _Clock();
  final List<StreamSubscription<Object?>> _subs = [];

  @override
  void initState() {
    super.initState();
    widget.shown?.addListener(_turn);
    widget.also?.addListener(_clock.tick);
    _turn();
  }

  @override
  void didUpdateWidget(FilmClock old) {
    super.didUpdateWidget(old);
    if (old.also != widget.also) {
      old.also?.removeListener(_clock.tick);
      widget.also?.addListener(_clock.tick);
    }
    if (old.player == widget.player && old.shown == widget.shown) return;
    old.shown?.removeListener(_turn);
    widget.shown?.addListener(_turn);
    _stop();
    _turn();
  }

  @override
  void dispose() {
    widget.shown?.removeListener(_turn);
    widget.also?.removeListener(_clock.tick);
    _stop();
    _clock.dispose();
    super.dispose();
  }

  void _turn() {
    if (widget.shown?.value == false) return _stop();
    if (_subs.isNotEmpty) return;
    final s = widget.player.stream;
    for (final Stream<Object?> news in [s.position, s.duration, s.buffering]) {
      _subs.add(news.listen((_) => _clock.tick()));
    }
    _clock.tick(); // what was missed meanwhile
  }

  void _stop() {
    for (final s in _subs) {
      unawaited(s.cancel());
    }
    _subs.clear();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _clock);
}

class _Clock extends ChangeNotifier {
  void tick() => notifyListeners();
}

/// Asks [read] whenever [on] tells of a change, and is built again only when the answer is another one.
class Live<T> extends StatefulWidget {
  const Live({super.key, required this.on, required this.read, required this.builder});
  final Listenable on;
  final T Function() read;
  final Widget Function(BuildContext context, T value) builder;

  @override
  State<Live<T>> createState() => _LiveState<T>();
}

class _LiveState<T> extends State<Live<T>> {
  late T _value = widget.read();

  @override
  void initState() {
    super.initState();
    widget.on.addListener(_look);
  }

  @override
  void didUpdateWidget(Live<T> old) {
    super.didUpdateWidget(old);
    if (old.on != widget.on) {
      old.on.removeListener(_look);
      widget.on.addListener(_look);
    }
    _value = widget.read();
  }

  @override
  void dispose() {
    widget.on.removeListener(_look);
    super.dispose();
  }

  void _look() {
    final now = widget.read();
    if (now != _value) setState(() => _value = now);
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _value);
}
