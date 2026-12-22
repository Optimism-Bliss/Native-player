import 'package:flutter_test/flutter_test.dart';
import 'package:torbox_strm_player/player/resume_point.dart';

void main() {
  const start = Duration(hours: 1, minutes: 5);
  Duration s(int v) => Duration(seconds: v);

  test('a link that stalls before the first picture reopens where the film was resumed', () {
    final r = ResumePoint()..opening(start);
    r.update(Duration.zero); // Player.open resets its state
    r.opened();
    expect(r.update(Duration.zero), isFalse); // Media3 reports zero while preparing
    expect(r.at, start);
    expect(r.reached, isFalse, reason: 'nothing watched yet: nothing to save');
  });

  test('the old episode still playing does not become the position of the new one', () {
    final r = ResumePoint()
      ..opening(Duration.zero)
      ..opened()
      ..pictureUp()
      ..update(s(2530));
    r.opening(Duration.zero);
    r.update(s(2531)); // still the old file while the new one is being prepared
    expect(r.at, Duration.zero);
    expect(r.reached, isFalse);
  });

  test('follows playback and tells a seek from normal progress', () {
    final r = ResumePoint()
      ..opening(start)
      ..opened();
    expect(r.update(start + s(1)), isFalse, reason: 'starting at the resume point is not a seek');
    r.pictureUp();
    expect(r.reached, isTrue);
    expect(r.update(start + s(2)), isFalse);
    expect(r.update(s(60)), isTrue);
    expect(r.update(Duration.zero), isTrue, reason: 'back to the beginning on purpose');
    expect(r.at, Duration.zero);
  });
}
