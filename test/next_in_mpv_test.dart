import 'package:flutter_test/flutter_test.dart';
import 'package:torbox_strm_player/player/next_up.dart';

/// The next episode, opened by mpv behind the one on screen.
void main() {
  late List<String> told;
  late Map<String, String> props;
  late NextInMpv behind;
  setUp(() {
    told = [];
    props = {'demuxer-cache-time': '1200.4', 'demuxer-cache-idle': 'yes'};
    behind = NextInMpv(
      prop: (name) async => props[name]!,
      setAll: (v) async => told.add(v.entries.map((e) => '${e.key}=${e.value}').join(' ')),
      command: (args) async => told.add(args.join(' ')),
    );
  });
  Future<void> at(int left, {bool wanted = true, bool stale = false}) => behind.onPosition(
    left: Duration(seconds: left),
    length: const Duration(seconds: 1200),
    address: wanted ? () async => 'next.mkv' : null,
    stale: () => stale,
  );

  testWidgets('once, in the last two minutes, when mpv has all of this film and nothing else to do', (t) async {
    await at(121);
    await at(119, wanted: false);
    expect(told, isEmpty);
    props['demuxer-cache-idle'] = 'no';
    await at(119);
    props = {'demuxer-cache-time': '1150', 'demuxer-cache-idle': 'yes'};
    await t.pump(const Duration(seconds: 2));
    await at(117);
    expect(told, isEmpty);
    props['demuxer-cache-time'] = '1199.1';
    await at(116);
    expect(told, isEmpty, reason: 'not asked with every picture');
    await t.pump(const Duration(seconds: 2));
    await at(110, stale: true);
    expect(told, isEmpty);
    await t.pump(const Duration(seconds: 2));
    await at(100);
    await at(90);
    expect(told.first, allOf(contains('keep-open=always'), contains('prefetch-playlist=yes'), contains('cache-secs=10')));
    expect(told.skip(1), ['loadfile next.mkv append']);
    await t.pump(const Duration(seconds: 2));
  });

  testWidgets('gone back to an earlier scene: nothing follows by itself, and it is opened again at the end', (t) async {
    await at(100);
    await t.pump(const Duration(seconds: 2));
    told.clear();
    await at(140);
    expect(told, isEmpty);
    expect(behind.isOpen, isTrue);
    await at(151);
    expect(behind.isOpen, isFalse);
    expect(told.first, 'playlist-clear');
    expect(told.last, allOf(contains('keep-open=yes'), contains('prefetch-playlist=no'), contains('cache-secs=300')));
    told.clear();
    await at(100);
    expect(told.last, 'loadfile next.mkv append');
    await t.pump(const Duration(seconds: 2));
  });

  testWidgets('mpv reads as before once the film is over, and lets go of a film nobody goes on to', (t) async {
    await behind.release();
    await behind.drop();
    expect(told, isEmpty);
    await at(100);
    told.clear();
    await behind.release();
    expect(told.single, contains('keep-open=yes'));
    await t.pump(const Duration(seconds: 2));
    await at(100);
    told.clear();
    await behind.drop();
    expect(told.first, startsWith('loadfile memory://'));
    expect(told.last, contains('keep-open=yes'));
    await t.pump(const Duration(seconds: 2));
  });
}
