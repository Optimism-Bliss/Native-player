import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:torbox_strm_player/player/sound_focus.dart';

class FakePlayer extends PlatformPlayer {
  FakePlayer() : super(configuration: const PlayerConfiguration());
  final log = <String>[];

  void _set(bool on) {
    state = state.copyWith(playing: on);
    playingController.add(on);
  }

  @override
  Future<void> play() async {
    log.add('play');
    _set(true);
  }

  @override
  Future<void> pause() async {
    log.add('pause');
    _set(false);
  }
}

void main() {
  final messenger = TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  const channel = MethodChannel('torboxstrm/sound');
  late FakePlayer fake;
  late Player player;
  late SoundFocus sound;
  final asked = <String>[];
  var inCall = false;

  Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 5));
  Future<void> says(String event) async {
    await messenger.handlePlatformMessage(channel.name, channel.codec.encodeMethodCall(MethodCall(event)), (_) {});
    await settle();
  }

  setUp(() async {
    asked.clear();
    inCall = false;
    messenger.setMockMethodCallHandler(channel, (call) async {
      asked.add(call.method);
      return call.method == 'take' ? !inCall : null;
    });
    fake = FakePlayer();
    player = Player(platformPlayer: fake);
    sound = SoundFocus(player);
  });
  tearDown(() => sound.close());

  test('a call pauses the film, which goes on afterwards', () async {
    await player.play();
    await settle();
    await says('interrupted');
    expect(player.state.playing, isFalse);
    expect(asked, ['take'], reason: 'the sound must stay asked for, or nobody says when the call is over');
    await says('back');
    expect(player.state.playing, isTrue);
    expect(fake.log, ['play', 'pause', 'play']);
  });

  test('paused by hand before the call: stays paused after it', () async {
    await player.play();
    await player.pause();
    await settle();
    await says('interrupted');
    await says('back');
    expect(fake.log, ['play', 'pause']);
    expect(asked, ['take', 'give']);
  });

  test('another player starts, or the headphones are pulled out: paused for good', () async {
    for (final event in ['lost', 'noisy']) {
      await player.play();
      await settle();
      await says(event);
      await says('back');
      expect(player.state.playing, isFalse, reason: event);
    }
  });

  test('play pressed during a call that keeps the sound', () async {
    inCall = true;
    await player.play();
    await settle();
    expect(player.state.playing, isFalse);
  });

  test('closed: nothing touches the player any more', () async {
    await player.play();
    await settle();
    sound.close();
    await settle();
    expect(asked.last, 'give');
    await sound.onEvent('noisy');
    expect(player.state.playing, isTrue);
  });
}
