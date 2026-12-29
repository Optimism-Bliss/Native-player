import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:torbox_strm_player/player/media3_player.dart';
import 'package:torbox_strm_player/player/player_host.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('torboxstrm/media3');
  final messenger = binding.defaultBinaryMessenger;

  Future<void> fromNative(String method, Object? args) =>
      messenger.handlePlatformMessage(channel.name, channel.codec.encodeMethodCall(MethodCall(method, args)), (_) {});

  test('Media3 as a media_kit backend: open, state, tracks, subtitles, release', () async {
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return call.method == 'create' ? true : null;
    });
    final player = Player(platformPlayer: Media3Player(options: {'tunneling': false}));
    await player.open(Media('https://s.example/s/a1', start: const Duration(seconds: 30)));
    final open = calls.firstWhere((c) => c.method == 'open').arguments as Map;
    expect(open['startMs'], 30000);

    final tracks = <Tracks>[];
    final sub = player.stream.tracks.listen(tracks.add);
    await fromNative('state', {
      'position': 45000,
      'duration': 120000,
      'buffered': 80000,
      'playing': true,
      'buffering': false,
      'volume': 100.0,
      'rate': 1.0,
      'width': 1920,
      'height': 800,
      'audio': [
        {'id': '0:0', 'title': null, 'language': 'en', 'codec': 'ac3', 'channels': 6, 'selected': true},
      ],
      'subs': [
        {'id': '1:0', 'title': 'Tiếng Việt', 'language': 'vi', 'codec': 'subrip', 'selected': true},
      ],
      'video': [
        {'id': '2:0', 'codec': 'hevc', 'width': 1920, 'height': 800, 'fps': 23.976, 'selected': true},
      ],
      'subsOff': false,
      'videoDecoder': 'OMX.amlogic.hevc.decoder.awesome',
      'dropped': 3,
      'fps': 23.976,
    });
    await Future<void>.delayed(Duration.zero);
    expect(player.state.position, const Duration(seconds: 45));
    expect(player.state.playing, isTrue);
    expect(player.state.track.audio.id, '0:0');
    expect(player.state.track.subtitle.id, '1:0');
    expect(player.state.tracks.audio.last.channelscount, 6);
    expect(tracks, isNotEmpty);
    final m3 = player.platform as Media3Player;
    expect(await m3.getProperty('hwdec-current'), 'OMX.amlogic.hevc.decoder.awesome');
    expect(await m3.getProperty('frame-drop-count'), '3');

    await player.setSubtitleTrack(SubtitleTrack.no());
    expect(calls.last.method, 'subOff');
    await player.setAudioTrack(const AudioTrack('0:0', null, 'en'));
    expect(calls.last.arguments, {'type': 'audio', 'id': '0:0'});

    // drawn by the app: the film is not opened again
    const srt = '1\r\n00:00:01,500 --> 00:00:03,000\r\n<i>Xin</i> chào\r\nbạn\r\n\r\n'
        '2\r\n00:00:04,000 --> 00:00:05,000\r\n{\\an8}Biển báo\r\n';
    await player.setSubtitleTrack(SubtitleTrack.data(srt, title: 'Server', language: 'vi'));
    expect(calls.last.method, 'extSub');
    final lines = calls.last.arguments as Map;
    expect(lines['starts'], [1500, 4000]);
    expect(lines['ends'], [3000, 5000]);
    expect(lines['texts'], ['<i>Xin</i> chào\nbạn', 'Biển báo']);
    expect(lines['top'], [false, true]);
    expect(lines['label'], 'Server');

    // only those can be moved in time
    expect(m3.canMoveSubtitle, isFalse);
    await fromNative('state', {
      'subs': [
        {'id': '1:0', 'title': 'Tiếng Việt', 'language': 'vi', 'codec': 'subrip', 'selected': false},
        {'id': 'external', 'title': 'Server', 'language': 'vi', 'codec': 'subrip', 'selected': true},
      ],
      'subsOff': false,
    });
    expect(m3.canMoveSubtitle, isTrue);
    await player.setProps({'sub-speed': '1.001', 'sub-delay': '-0.5'});
    await m3.command(['add', 'sub-delay', '0.1']);
    await player.setProps({'sub-pos': '78'});
    expect(calls.last.method, 'subPlace');
    expect(calls.last.arguments, {'delayMs': -400, 'speed': 1.001, 'pos': 78.0});
    expect(await player.prop('sub-delay'), '-0.4');

    // the size goes with the rest of the style
    await m3.setSubtitleStyle({'scale': 1.0, 'bold': true});
    await player.setProps({'sub-scale': '1.5'});
    expect(calls.last.method, 'subStyle');
    expect(calls.last.arguments, {'scale': 1.5, 'bold': true});

    await sub.cancel();
    await player.dispose();
    expect(calls.last.method, 'release');
    messenger.setMockMethodCallHandler(channel, null);
  });
}
