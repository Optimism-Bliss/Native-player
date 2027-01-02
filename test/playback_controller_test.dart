import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:torbox_strm_player/bridge.dart';
import 'package:torbox_strm_player/player/hdr/hdr_service.dart';
import 'package:torbox_strm_player/player/page_link.dart';
import 'package:torbox_strm_player/player/playback_controller.dart';
import 'package:torbox_strm_player/player/player_host.dart';
import 'package:torbox_strm_player/player/player_settings.dart';

/// The native half of the Media3 player (Media3Host.kt), played by the test. A link sends its film at once, unless it
/// is in [dead]: then the player waits for data that never comes.
class FakeNative {
  FakeNative(this._messenger) {
    _messenger.setMockMethodCallHandler(_channel, _call);
    _messenger.setMockMethodCallHandler(const MethodChannel('torboxstrm/hdr'), (_) async => null);
  }

  static const _channel = MethodChannel('torboxstrm/media3');
  final TestDefaultBinaryMessenger _messenger;

  /// What the player was told, in order: `open ep1 @65`, `stop`, `release`…
  final log = <String>[];
  final lengths = <String, Duration>{};
  final dead = <String>{};
  Completer<void>? releasing;

  /// Says nothing about a link that does not answer, not even that it waits.
  bool silent = false;

  /// What came about the picture of the film after it was opened.
  final dolbyVision = <Object?>[];

  /// Jumps that may end at a key frame before the place asked for, in seconds.
  final rough = <int>[];

  /// Subtitle the app draws itself, and where it was moved to (ms).
  String? subtitle;
  final subDelays = <int>[];

  String film = '';
  int at = 0, length = 0;
  bool playing = false, buffering = false, ended = false;

  Iterable<String> get opened => log.where((l) => l.startsWith('open')).map((l) => l.substring(5));

  Future<Object?> _call(MethodCall call) async {
    final a = call.arguments;
    switch (call.method) {
      case 'create':
        return true;
      case 'open':
        film = Uri.parse((a as Map)['url'] as String).pathSegments.last.split('.').first;
        at = a['startMs'] as int;
        length = 0;
        playing = a['play'] as bool;
        buffering = true;
        ended = false;
        log.add('open $film @${at ~/ 1000}${playing ? '' : ' paused'}');
        if (!silent) unawaited(tell());
        if (!dead.contains(film)) unawaited(Future(picture));
      case 'stop':
        log.add('stop');
        at = length = 0;
        playing = buffering = ended = false;
        unawaited(tell());
      case 'release':
        log.add('release');
        await releasing?.future;
      case 'play' || 'pause':
        playing = call.method == 'play';
        log.add(call.method);
        unawaited(tell());
      case 'seek':
        at = (a as Map)['ms'] as int;
        ended = false;
        log.add('seek @${at ~/ 1000}');
        if (a['rough'] == true) rough.add(at ~/ 1000);
        unawaited(tell());
      case 'header':
        dolbyVision.add((a as Map)['dv']);
      case 'extSub':
        subtitle = (a as Map)['label'] as String?;
        unawaited(tell());
      case 'subPlace':
        subDelays.add((a as Map)['delayMs'] as int);
    }
    return null;
  }

  Future<void> _send(String method, Object? args) =>
      _messenger.handlePlatformMessage(_channel.name, _channel.codec.encodeMethodCall(MethodCall(method, args)), (_) {});

  Future<void> tell() => _send('state', {
    'position': at,
    'duration': length,
    'buffered': at,
    'playing': playing,
    'buffering': buffering,
    'ended': ended,
    if (subtitle != null)
      'subs': [
        {'id': 'external', 'title': subtitle, 'codec': 'subrip', 'selected': true},
      ],
  });

  /// The first data is there.
  Future<void> picture() {
    length = (lengths[film] ?? const Duration(minutes: 50)).inMilliseconds;
    buffering = false;
    return tell();
  }

  Future<void> playTo(int seconds) {
    at = seconds * 1000;
    return tell();
  }

  /// No more data comes.
  Future<void> stall() {
    dead.add(film);
    buffering = true;
    return tell();
  }

  /// The player stopped with an error; it is still meant to play.
  Future<void> fail(String message) async {
    buffering = false;
    await tell();
    await _send('error', message);
  }

  Future<void> end({int? seconds}) {
    at = seconds == null ? length : seconds * 1000;
    playing = false;
    ended = true;
    return tell();
  }
}

void main() {
  const limit = Timeout(Duration(seconds: 5));
  late FakeNative native;
  final saved = <String>[];
  const network = 'ERROR_CODE_IO_NETWORK_CONNECTION_FAILED: reset';
  final other = AltOption(label: 'Bản khác', url: Uri.parse('https://s.example/s/other.mkv'), library: true);

  /// Inside the test, not in setUp: futures kept in statics belong to the clock of the test that made them.
  void begin(WidgetTester t) {
    SharedPreferences.setMockInitialValues({});
    PlayerSettings.autoNext = true;
    HdrService.resetForTest();
    PlaybackController.resetForTest();
    saved.clear();
    native = FakeNative(t.binding.defaultBinaryMessenger);
  }

  PlayRequest request({int episodes = 1, int start = 0, String path = 's'}) => PlayRequest(
    queue: [
      for (var i = 1; i <= episodes; i++)
        QueueItem(key: 'episode-$i', url: Uri.parse('https://s.example/$path/ep$i.mkv'), title: 'Tập $i'),
    ],
    index: 0,
    start: Duration(seconds: start),
  );

  PlaybackController controller(PlayRequest r, {PageLink? page}) => PlaybackController(
    request: r,
    page: page,
    onProgress: (key, pos, dur) => saved.add('$key ${pos.inSeconds}'),
  );

  /// Runs [body] with the player open on [r], then closes it.
  void film(
    String name,
    PlayRequest Function() r,
    Future<void> Function(WidgetTester t, PlaybackController c) body, {
    void Function()? before,
    PageLink? page,
  }) => testWidgets(name, (t) async {
    begin(t);
    before?.call();
    PlayerHost.shared = await PlayerHost.createMedia3();
    final c = controller(r(), page: page);
    await c.init();
    await t.pump(const Duration(milliseconds: 10));
    await body(t, c);
    await c.dispose();
    await t.pump(const Duration(minutes: 1));
  }, timeout: limit);

  film('a link that never sends anything is opened again where the film was resumed, then given up', () => request(start: 3900), (
    t,
    c,
  ) async {
    expect(c.opening.value, isTrue);
    for (var i = 0; i < 30; i++) {
      await t.pump(const Duration(seconds: 5));
    }
    expect(native.opened, ['ep1 @3900', 'ep1 @3900', 'ep1 @3900']);
    expect(c.error.value, isNotNull);
    expect(c.opening.value, isFalse);
    expect(saved, isEmpty, reason: 'nothing was watched: the place kept on the server must stay');
    native.dead.clear();
    await c.retry();
    await t.pump(const Duration(milliseconds: 10));
    expect(native.opened.last, 'ep1 @3900');
    expect(c.error.value, isNull);
    expect(c.opening.value, isFalse);
  }, before: () => native.dead.add('ep1'));

  film('the same when the player does not even say that it waits', request, (t, c) async {
    await t.pump(const Duration(minutes: 3));
    expect(native.opened.length, 3);
    expect(c.error.value, isNotNull);
  }, before: () => native
    ..silent = true
    ..dead.add('ep1'));

  film('a link that breaks half-way goes on from there; one breakage is one reopening', request, (t, c) async {
    await native.playTo(100);
    await native.playTo(200);
    await native.fail(network);
    await native.fail(network);
    await t.pump(const Duration(milliseconds: 100));
    expect(c.recovering.value, isTrue);
    expect(c.error.value, isNull);
    native.at = 0;
    await native.tell(); // the player forgets the place
    await t.pump(const Duration(seconds: 2));
    expect(native.opened, ['ep1 @0', 'ep1 @200']);
    expect(c.recovering.value, isFalse);
    await native.playTo(210);
    c.reportProgress(force: true);
    expect(saved.last, 'episode-1 210');
  });

  film('a film that was playing gets five reopenings, further and further apart', request, (t, c) async {
    await native.playTo(100);
    native.dead.add('ep1');
    for (var i = 1; i <= 5; i++) {
      await native.fail(network);
      await t.pump(const Duration(seconds: 1));
      expect(native.opened.length, i, reason: 'not at once');
      await t.pump(const Duration(seconds: 15));
      expect(native.opened.length, i + 1);
      expect(c.error.value, isNull);
    }
    await native.fail(network);
    await t.pump(const Duration(seconds: 20));
    expect(native.opened.length, 6);
    expect(c.error.value, isNotNull);
  });

  film('closing while the link is being reopened still saves the place', request, (t, c) async {
    await native.playTo(500);
    native.dead.add('ep1');
    await native.fail(network);
    await t.pump(const Duration(seconds: 2));
    expect(native.opened.last, 'ep1 @500');
    saved.clear();
    await c.dispose();
    expect(saved, ['episode-1 500']);
  });

  film('a stall in the middle: opened again after half a minute, but not on pause', request, (t, c) async {
    await native.playTo(100);
    await native.stall();
    await t.pump(const Duration(seconds: 20));
    await c.player.pause();
    await t.pump(const Duration(seconds: 60));
    expect(native.opened.length, 1);
    await c.player.play();
    await t.pump(const Duration(seconds: 10));
    expect(native.opened.length, 1, reason: 'the wait starts when the viewer wants the film to go on');
    await t.pump(const Duration(seconds: 25));
    expect(native.opened.toList(), ['ep1 @0', 'ep1 @100']);
  });

  film('data that comes back by itself in the last moment: nothing is opened again', request, (t, c) async {
    await native.playTo(100);
    await native.stall();
    await t.pump(const Duration(seconds: 30, milliseconds: 100));
    expect(c.recovering.value, isTrue);
    native.buffering = false;
    await native.playTo(101);
    await t.pump(const Duration(seconds: 5));
    expect(native.opened.length, 1);
    expect(c.recovering.value, isFalse);
    await native.playTo(140);
    c.reportProgress(force: true);
    expect(saved.last, 'episode-1 140');
  });

  film('pause pressed while the link is being reopened: the film comes back paused', request, (t, c) async {
    await native.playTo(100);
    await native.stall();
    await t.pump(const Duration(seconds: 30, milliseconds: 100));
    await c.player.pause();
    native.dead.clear();
    await t.pump(const Duration(seconds: 2));
    expect(native.opened.last, 'ep1 @100 paused');
    expect(c.opening.value, isFalse, reason: 'the first picture is all there is to wait for');
  });

  film('a connection cut looks like the end: goes on from there once, the second time it is the end', () => request(episodes: 2), (
    t,
    c,
  ) async {
    await native.playTo(990);
    await native.end(seconds: 1000);
    await t.pump(const Duration(milliseconds: 400));
    expect(c.index.value, 0);
    await t.pump(const Duration(seconds: 2));
    expect(native.opened.toList(), ['ep1 @0', 'ep1 @1000']);
    await native.end(seconds: 1001);
    await t.pump(const Duration(seconds: 2));
    expect(c.index.value, 1);
    expect(native.opened.last, 'ep2 @0');
  });

  film('the real end: next episode, the old one not saved over the new', () => request(episodes: 2), (t, c) async {
    await native.playTo(2990);
    await native.end();
    await t.pump(const Duration(seconds: 1));
    expect(native.opened.toList(), ['ep1 @0', 'ep2 @0']);
    // the old film is stopped before the next one is looked at
    expect(native.log.indexOf('stop'), lessThan(native.log.indexOf('open ep2 @0')));
    expect(saved.where((s) => s.startsWith('episode-2')), isEmpty);
    await native.playTo(30);
    await c.dispose();
    expect(saved.last, 'episode-2 30');
  });

  film('next episode while the link of this one is being reopened: only the new one opens', () => request(episodes: 2), (
    t,
    c,
  ) async {
    await native.playTo(300);
    await native.fail(network);
    await t.pump(const Duration(milliseconds: 200));
    await c.next();
    await t.pump(const Duration(seconds: 20));
    expect(native.opened.toList(), ['ep1 @0', 'ep2 @0']);
    expect(c.recovering.value, isFalse);
    expect(c.error.value, isNull);
  });

  film('a file the device cannot play is not opened over and over', request, (t, c) async {
    await native.playTo(1);
    await native.fail('ERROR_CODE_DECODING_FORMAT_UNSUPPORTED: av1');
    await t.pump(const Duration(seconds: 20));
    expect(native.opened.length, 1);
    expect(c.error.value, contains('không giải mã được'));
    expect(native.log.last, 'stop');
  });

  film('an addon answering with a short error clip: said so, and the place is kept for the next source', () => request(start: 1200, path: 'x'), (
    t,
    c,
  ) async {
    expect(c.error.value, contains('không có đúng file phim'));
    expect(saved, isEmpty);
    native.lengths.clear();
    await c.pickAlternative(other, key: 'episode-1');
    await t.pump(const Duration(milliseconds: 100));
    expect(native.opened.last, 'other @1198');
    expect(c.error.value, isNull);
  }, before: () => native.lengths['ep1'] = const Duration(seconds: 30));

  film('a source picked for the episode before is not opened in place of this one', () => request(episodes: 2), (t, c) async {
    await c.next();
    await t.pump(const Duration(milliseconds: 100));
    await c.pickAlternative(other, key: 'episode-1');
    await t.pump(const Duration(seconds: 5));
    expect(native.opened.toList(), ['ep1 @0', 'ep2 @0']);
  });

  {
    final page = StreamController<Object>.broadcast();
    final sent = <Map<String, Object?>>[];
    final link = PageLink(incoming: page.stream, send: (m) async => sent.add(m));
    const a = AltOption(label: 'A', token: 'ta', cached: false), b = AltOption(label: 'B', token: 'tb');
    AltUrl answer(AltOption o, {bool confirm = false}) => AltUrl(
      key: 'episode-1',
      token: o.token,
      url: confirm ? null : Uri.parse('https://s.example/x/${o.token}.mkv'),
      error: confirm ? 'CHƯA được cache' : '',
      confirm: confirm,
    );
    Iterable<Object?> picks() => sent.where((m) => m['type'] == 'altPick').map((m) => '${m['token']} ${m['confirm']}');

    film('a source not in the cache is opened only after the viewer agreed', request, (t, c) async {
      sent.clear();
      await c.pickAlternative(a, key: 'episode-1');
      page.add(answer(a, confirm: true));
      await t.pump(const Duration(milliseconds: 100));
      expect(native.opened.toList(), ['ep1 @0']);
      final ask = c.altConfirm.value!;
      expect(ask.reason, 'CHƯA được cache');
      await c.pickAlternative(ask.option, key: ask.key, confirm: true);
      page.add(answer(a));
      await t.pump(const Duration(milliseconds: 100));
      expect(picks(), ['ta false', 'ta true']);
      expect(native.opened.last, startsWith('ta @'));
    }, page: link);

    film('the link of a source picked before another one is not opened', request, (t, c) async {
      await c.pickAlternative(a, key: 'episode-1');
      await c.pickAlternative(b, key: 'episode-1');
      page.add(answer(a));
      await t.pump(const Duration(milliseconds: 100));
      expect(native.opened.toList(), ['ep1 @0']);
      page.add(answer(b));
      await t.pump(const Duration(milliseconds: 100));
      expect(native.opened.last, startsWith('tb @'));
    }, page: link);

    film('a page that never answers is given up on, and its late link ignored', request, (t, c) async {
      await c.pickAlternative(a, key: 'episode-1');
      await t.pump(const Duration(seconds: 91));
      expect(c.notice.value, contains('không trả lời'));
      page.add(answer(a));
      await t.pump(const Duration(milliseconds: 100));
      expect(native.opened.toList(), ['ep1 @0']);
    }, page: link);
  }

  testWidgets('the next film waits for the last session to end; closed while waiting, it never opens', (t) async {
    begin(t);
    PlayerHost.shared = await PlayerHost.createMedia3();
    final first = controller(request());
    await first.init();
    await t.pump(const Duration(milliseconds: 10));
    final slow = native.releasing = Completer();
    unawaited(first.dispose());
    PlayerHost.shared = null;
    final second = controller(request(episodes: 2)), third = controller(request(episodes: 3, start: 60));
    unawaited(second.init());
    await t.pump(const Duration(milliseconds: 100));
    unawaited(second.dispose());
    PlayerHost.shared = await PlayerHost.createMedia3();
    unawaited(third.init());
    await t.pump(const Duration(seconds: 1));
    expect(native.log, ['stop', 'open ep1 @0', 'release']);
    native.releasing = null;
    slow.complete();
    await t.pump(const Duration(milliseconds: 100));
    expect(native.log, ['stop', 'open ep1 @0', 'release', 'stop', 'open ep1 @60']);
    expect(second.initialized, isFalse);
    expect(third.initialized, isTrue);
    await third.dispose();
    await t.pump(const Duration(minutes: 1));
  }, timeout: limit);

  testWidgets('quitting saves the place of the film that is open', (t) async {
    begin(t);
    PlayerHost.shared = await PlayerHost.createMedia3();
    final c = controller(request());
    await c.init();
    await t.pump(const Duration(milliseconds: 10));
    await native.playTo(777);
    unawaited(PlaybackController.saveAndStop());
    expect(saved, ['episode-1 777']);
    await t.pump(const Duration(minutes: 1));
    expect(native.log.last, 'release');
  }, timeout: limit);
}
