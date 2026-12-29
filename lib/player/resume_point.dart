/// Where the viewer is in the current file: the place to reopen at after a stall or an error, and what gets saved.
///
/// The player also reports positions that are not places the viewer has been: the old file's while the next one is
/// being prepared, and zero while a file opens. Taking those made a film resumed at 1:05:00 restart from 0:00 when its
/// link stalled before the first picture, and could save the old episode's position under the new one.
class ResumePoint {
  Duration _at = Duration.zero;
  bool _opened = false, _pictureUp = false, _running = false, _reached = false;

  Duration get at => _at;

  /// The viewer has been somewhere in this film; before that there is nothing to save.
  bool get reached => _reached;

  /// The player has reported a place in the file since it took it: the film is on.
  bool get running => _running;

  /// A file is about to be opened at [start]; the player still holds the previous one. [again]: the same film goes on
  /// from where it was, a place still worth saving.
  void opening(Duration start, {bool again = false}) {
    _at = start;
    _opened = _pictureUp = _running = false;
    if (!again) _reached = false;
  }

  /// The player has taken the file: what it reports from here on is about this file.
  void taken() => _opened = true;
  bool get opened => _opened;

  /// The link broke: the film stays where it was, whatever the player still says about it.
  void hold() => _opened = _running = false;

  /// The first picture is up: zero now means the beginning.
  void pictureUp() => _pictureUp = true;

  /// A position from the player. True when it is a jump (seek / chapter) from the last one.
  bool update(Duration position) {
    if (!_opened || (position == Duration.zero && !_pictureUp)) return false;
    final jump = (position - _at).inMilliseconds.abs() > 4000;
    _at = position;
    _running = _reached = true;
    return jump;
  }
}
