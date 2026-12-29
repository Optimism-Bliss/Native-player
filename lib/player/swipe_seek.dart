/// Arithmetic of a horizontal swipe over the picture: how far the film moves for a finger that moved [dx].
class SwipeSeek {
  const SwipeSeek({required this.from, required this.duration});

  final Duration from;
  final Duration duration;

  /// Time covered by a swipe over the whole width: a tenth of the film, between one and five minutes.
  Duration get span {
    final tenth = duration ~/ 10;
    final wide = tenth < const Duration(minutes: 1)
        ? const Duration(minutes: 1)
        : tenth > const Duration(minutes: 5)
        ? const Duration(minutes: 5)
        : tenth;
    return wide > duration ? duration : wide;
  }

  Duration target(double dx, double width) {
    if (width <= 0 || duration <= Duration.zero) return from;
    final to = from + span * (dx / width);
    if (to < Duration.zero) return Duration.zero;
    return to > duration ? duration : to;
  }
}
