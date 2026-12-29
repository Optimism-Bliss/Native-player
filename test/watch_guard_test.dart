import 'package:flutter_test/flutter_test.dart';
import 'package:torbox_strm_player/player/player_settings.dart';
import 'package:torbox_strm_player/player/watch_guard.dart';

void main() {
  late DateTime now;
  late WatchGuard g;
  late int pauses;
  late List<String> said;
  Future<void> pause() async => pauses++;

  setUp(() {
    now = DateTime(2026, 1, 1, 22);
    g = WatchGuard(now: () => now);
    pauses = 0;
    said = [];
    PlayerSettings.askAfterHours = 3;
    g.attach(pause: pause, say: said.add);
  });

  testWidgets('sleep timer: warns a minute before, then stops the film', (t) async {
    g.sleepIn(const Duration(minutes: 15));
    await t.pump(const Duration(minutes: 14));
    expect((said.length, pauses), (1, 0));
    await t.pump(const Duration(minutes: 1));
    expect((pauses, g.stopped.value, g.sleepAt.value), (1, GuardStop.sleepTimer, null));
    g.resume();
    expect(g.stopped.value, isNull);
  });

  testWidgets('sleep timer goes on over a change of film, and does nothing without one', (t) async {
    g.sleepIn(const Duration(minutes: 15));
    Future<void> next() async => pauses += 10;
    g.attach(pause: next, say: said.add);
    g.detach(pause); // the old player closes after the new one opened
    await t.pump(const Duration(minutes: 15));
    expect(pauses, 10);
    g.detach(next);
    g.sleepIn(const Duration(minutes: 1));
    await t.pump(const Duration(minutes: 1));
    expect((pauses, g.stopped.value), (10, null));
  });

  testWidgets('switched off or changed: the old time no longer counts', (t) async {
    g.sleepIn(const Duration(minutes: 15));
    g.sleepIn(null);
    await t.pump(const Duration(minutes: 20));
    expect((pauses, said.length), (0, 0));
  });

  test('end of episode: holds the next one once; the last episode clears it', () {
    g.sleepAfterEpisode();
    expect(g.holdNext(more: true), true);
    expect(g.stopped.value, GuardStop.episodeEnd);
    g.resume();
    expect(g.holdNext(more: true), false);
    g.sleepAfterEpisode();
    expect(g.holdNext(more: false), false);
    expect(g.sleepAtEnd.value, false);
  });

  test('asks after hours without a touch: episodes starting by themselves are none', () {
    now = now.add(const Duration(hours: 2));
    expect(g.holdNext(more: true), false);
    now = now.add(const Duration(hours: 1));
    expect(g.holdNext(more: true), true);
    expect(g.stopped.value, GuardStop.idle);
    g.resume();
    expect(g.holdNext(more: true), false);
    now = now.add(const Duration(hours: 9));
    PlayerSettings.askAfterHours = 0;
    expect(g.holdNext(more: true), false);
  });
}
