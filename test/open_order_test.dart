import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:torbox_strm_player/bridge.dart';
import 'package:torbox_strm_player/player/film_links.dart';
import 'package:torbox_strm_player/player/hdr/dovi_config.dart';
import 'package:torbox_strm_player/player/hdr/hdr_service.dart';
import 'package:torbox_strm_player/player/playback_controller.dart';
import 'package:torbox_strm_player/player/player_host.dart';

import 'playback_controller_test.dart' show FakeNative;

/// The server answers when the test says so; the player gets the links as they are.
class _Slow extends FilmLinks {
  final asked = <String>[], guessed = <String>[], forgotten = <String>[];
  final answer = Completer<FilmSource>();

  @override
  Future<FilmSource> source(Uri stable, {bool guess = false}) {
    asked.add(stable.pathSegments.last);
    return answer.future;
  }

  @override
  void look(Uri url, {bool guess = false}) => guess ? guessed.add(url.pathSegments.last) : source(url).ignore();

  @override
  void forget(Uri stable) => forgotten.add(stable.pathSegments.last);

  @override
  Future<String> forPlayer(Uri url, {bool ahead = false}) async => url.toString();
}

/// In which order a film is opened: nothing that can go on beside the player holds it up.
void main() {
  late FakeNative native;
  late _Slow links;
  final plain = FilmLinks.instance;

  Future<PlaybackController> open(WidgetTester t, {int start = 0, DoviConfig? known}) async {
    SharedPreferences.setMockInitialValues({});
    HdrService.resetForTest();
    PlaybackController.resetForTest();
    native = FakeNative(t.binding.defaultBinaryMessenger);
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('torboxstrm/hdr'), (_) async => {'hdr10': true});
    FilmLinks.instance = links = _Slow();
    addTearDown(() => FilmLinks.instance = plain);
    if (known != null) HdrService.rememberForTest('episode-1|', known);
    PlayerHost.shared = await PlayerHost.createMedia3();
    final c = PlaybackController(
      request: PlayRequest(
        queue: [
          for (var i = 1; i <= 2; i++)
            QueueItem(key: 'episode-$i', url: Uri.parse('https://s.example/s/ep$i.mkv'), title: 'Tập $i'),
        ],
        index: 0,
        start: Duration(seconds: start),
      ),
      onProgress: (_, _, _) {},
    );
    unawaited(c.init());
    await t.pump(const Duration(milliseconds: 10));
    return c;
  }

  Future<void> close(WidgetTester t, PlaybackController c) async {
    await c.dispose();
    await t.pump(const Duration(minutes: 1));
  }

  testWidgets('the film is opened while its link and header are still on their way; the header follows', (t) async {
    final c = await open(t);
    expect(links.asked.first, 'ep1.mkv', reason: 'asked first of all');
    expect(native.opened, ['ep1 @0']);
    expect(native.dolbyVision, isEmpty);
    links.answer.complete(FilmSource('https://s.example/gone', status: 404));
    for (var i = 0; i < 5; i++) {
      await t.pump(const Duration(milliseconds: 10));
    }
    expect(native.dolbyVision, [null], reason: 'whoever waits for the header need not wait any longer');
    await close(t, c);
  });

  testWidgets('a film that cannot be shown in its colours here stops with the reason', (t) async {
    final c = await open(t, known: const DoviConfig(profile: 5, level: 6, blCompat: 0));
    await t.pump(const Duration(milliseconds: 50));
    expect(c.error.value, contains('Dolby Vision P5'));
    expect(native.log.last, 'stop');
    expect(native.playing, isFalse);
    await close(t, c);
  });

  testWidgets('a link that broke is asked for again', (t) async {
    final c = await open(t);
    await native.playTo(100);
    expect(links.forgotten, isEmpty);
    await native.fail('ERROR_CODE_IO_BAD_HTTP_STATUS: Response code: 403');
    await t.pump(const Duration(seconds: 2));
    expect(native.opened, ['ep1 @0', 'ep1 @100']);
    expect(links.forgotten, ['ep1.mkv']);
    await close(t, c);
  });

  testWidgets('once the film is on, the link of the next episode is looked up too', (t) async {
    final c = await open(t);
    expect(links.guessed, isEmpty);
    await t.pump(const Duration(seconds: 3));
    expect(links.guessed, ['ep2.mkv']);
    await c.next();
    await t.pump(const Duration(seconds: 3));
    expect(links.guessed, ['ep2.mkv'], reason: 'nothing comes after the last one');
    await close(t, c);
  });

  testWidgets('long jumps may end at a key frame, short ones and the end of an intro not', (t) async {
    final c = await open(t);
    await native.playTo(100);
    await c.seekRelative(const Duration(seconds: 10));
    await t.pump(const Duration(seconds: 1));
    await c.player.seek(const Duration(seconds: 900));
    await t.pump(const Duration(seconds: 1));
    await c.seekExactly(const Duration(seconds: 1000));
    expect(native.log.where((l) => l.startsWith('seek')), ['seek @110', 'seek @900', 'seek @1000']);
    expect(native.rough, [900]);
    await close(t, c);
  });

  testWidgets('"10 seconds on" pressed six times in a row goes a minute on, in two jumps', (t) async {
    final c = await open(t);
    await native.playTo(100);
    native.buffering = true; // nothing comes in meanwhile
    for (var i = 1; i <= 6; i++) {
      await c.seekRelative(const Duration(seconds: 10));
      expect(c.player.state.position, Duration(seconds: 100 + i * 10));
      await t.pump(const Duration(milliseconds: 40));
      await native.tell(); // the player tells where it is now and then
      expect(c.player.state.position, Duration(seconds: 100 + i * 10), reason: 'the progress bar does not fall back');
    }
    await t.pump(const Duration(seconds: 1));
    expect(native.log.where((l) => l.startsWith('seek')), ['seek @110', 'seek @160']);
    expect(native.rough, isEmpty);
    await close(t, c);
  });

  testWidgets('the key held down: the place it was let go at, and only then may it be a key frame', (t) async {
    final c = await open(t);
    await native.playTo(100);
    native.buffering = true;
    for (var i = 0; i < 31; i++) {
      await c.seekRelative(const Duration(seconds: 5));
      await t.pump(const Duration(milliseconds: 48));
    }
    await t.pump(const Duration(seconds: 1));
    expect(native.at, 255000);
    expect(native.log.where((l) => l.startsWith('seek')).length, lessThan(6));
    expect(native.rough.last, 255);
    // another film starts anew
    await c.seekRelative(const Duration(seconds: 5));
    await c.next();
    await t.pump(const Duration(seconds: 1));
    expect(native.log.last, 'open ep2 @0');
    await close(t, c);
  });
}
