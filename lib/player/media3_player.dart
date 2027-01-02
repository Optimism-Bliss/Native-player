import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:path_provider/path_provider.dart';

import '../util/log.dart';
import 'player_host.dart';
import 'subtitle_cues.dart';
import 'subtitle_state.dart';

/// Android TV: Media3 ExoPlayer as a media_kit backend.
///
/// The picture is a SurfaceView under the (transparent) Flutter surface in MainActivity
/// (Media3Host.kt), so the hardware composer puts video and controls together: no GPU copy,
/// like Fladder's TV player, while the app's own Flutter player UI (PlayerScreen) drives it
/// exactly like libmpv — same controls, progress bar, track sheets, server subtitles, settings.
///
/// Track ids are `group:track` from Media3's current tracks; [getProperty] answers the few
/// mpv property names the app reads (playback info, chapters, frame rate).
class Media3Player extends PlatformPlayer {
  Media3Player({required Map<String, Object?> options}) : super(configuration: const PlayerConfiguration()) {
    _ensureHandler();
    _active = this;
    _ready = _channel.invokeMethod<bool>('create', options).then((_) {
      if (!completer.isCompleted) completer.complete();
    });
  }

  static const _channel = MethodChannel('torboxstrm/media3');
  static Media3Player? _active;
  static bool _handler = false;
  late final Future<void> _ready;
  bool _disposed = false;
  Map<Object?, Object?> _info = const {};

  static void _ensureHandler() {
    if (_handler) return;
    _handler = true;
    _channel.setMethodCallHandler((call) async {
      final p = _active;
      if (p == null || p._disposed) return;
      switch (call.method) {
        case 'state':
          if (call.arguments is Map) p._onState(call.arguments as Map);
        case 'log':
          appLog('${call.arguments}');
        case 'error':
          final e = '${call.arguments}';
          if (!p.errorController.isClosed) p.errorController.add(e);
      }
    });
  }

  Future<Object?> _call(String method, [Map<String, Object?>? args]) async {
    if (_disposed) return null;
    await _ready;
    try {
      return await _channel.invokeMethod<Object?>(method, args);
    } on PlatformException catch (e) {
      appLog('media3 $method: ${e.message}');
      return null;
    }
  }

  // ---------------- state from Kotlin ----------------

  static Duration _ms(Object? v) => Duration(milliseconds: (v as num?)?.toInt() ?? 0);

  void _onState(Map s) {
    _info = s;
    // a jump held back: the player does not know of it yet
    final position = _next?.to ?? _ms(s['position']);
    final duration = _ms(s['duration']);
    final buffer = _ms(s['buffered']);
    final playing = s['playing'] == true;
    final buffering = s['buffering'] == true;
    if (!buffering && _gate == null) _jumpedFrom = null;
    final completed = s['ended'] == true;
    final volume = (s['volume'] as num?)?.toDouble() ?? 100;
    final rate = (s['rate'] as num?)?.toDouble() ?? 1;
    final w = (s['width'] as num?)?.toInt();
    final h = (s['height'] as num?)?.toInt();

    AudioTrack audio(Map t) => AudioTrack(
      '${t['id']}',
      t['title'] as String?,
      t['language'] as String?,
      codec: t['codec'] as String?,
      channelscount: (t['channels'] as num?)?.toInt(),
      isDefault: t['default'] == true,
    );
    SubtitleTrack sub(Map t) => SubtitleTrack(
      '${t['id']}',
      t['title'] as String?,
      t['language'] as String?,
      codec: t['codec'] as String?,
      isDefault: t['default'] == true,
    );
    VideoTrack video(Map t) => VideoTrack(
      '${t['id']}',
      null,
      null,
      codec: t['codec'] as String?,
      w: (t['width'] as num?)?.toInt(),
      h: (t['height'] as num?)?.toInt(),
      fps: (t['fps'] as num?)?.toDouble(),
    );
    List<Map> list(String k) => [
      for (final t in (s[k] as List?) ?? const [])
        if (t is Map) t,
    ];

    final hdr = this.hdr;
    final audios = list('audio'), subs = list('subs'), videos = list('video');
    final tracks = Tracks(
      video: [VideoTrack.auto(), VideoTrack.no(), ...videos.map(video)],
      audio: [AudioTrack.auto(), AudioTrack.no(), ...audios.map(audio)],
      subtitle: [SubtitleTrack.auto(), SubtitleTrack.no(), ...subs.map(sub)],
    );
    final selAudio = audios.where((t) => t['selected'] == true).firstOrNull;
    final selSub = subs.where((t) => t['selected'] == true).firstOrNull;
    final selVideo = videos.where((t) => t['selected'] == true).firstOrNull;
    final track = Track(
      video: selVideo == null ? VideoTrack.auto() : video(selVideo),
      audio: selAudio == null ? AudioTrack.auto() : audio(selAudio),
      subtitle: s['subsOff'] == true || selSub == null ? SubtitleTrack.no() : sub(selSub),
    );
    // colour signalling the decoder reported (HdrSupport.describeColor): the "HDR10" chip and the diagnostics
    final input = hdr['input'] is Map ? hdr['input'] as Map : const {};
    final params = VideoParams(
      w: w,
      h: h,
      dw: w,
      dh: h,
      primaries: input['primaries'] as String?,
      gamma: input['transfer'] as String?,
      colorlevels: input['range'] as String?,
    );

    final sameParams = params == state.videoParams;
    state = state.copyWith(
      position: position,
      duration: duration,
      buffer: buffer,
      playing: playing,
      buffering: buffering,
      completed: completed,
      volume: volume,
      rate: rate,
      width: w,
      height: h,
      tracks: tracks,
      track: track,
      videoParams: params,
    );
    if (playingController.isClosed) return;
    positionController.add(position);
    durationController.add(duration);
    bufferController.add(buffer);
    playingController.add(playing);
    bufferingController.add(buffering);
    completedController.add(completed);
    volumeController.add(volume);
    rateController.add(rate);
    widthController.add(w);
    heightController.add(h);
    tracksController.add(tracks);
    trackController.add(track);
    if (!sameParams) videoParamsController.add(params); // it comes twice a second, whoever hears it draws
  }

  /// Colour signalling, decoder type and Dolby Vision decision of the current file (Media3Host.kt `hdr`).
  Map<Object?, Object?> get hdr => _info['hdr'] is Map ? _info['hdr'] as Map<Object?, Object?> : const {};

  /// Ids the app treats as "real" tracks (for its ActiveTracks).
  String get selectedAudioId => state.track.audio.id;
  String get selectedSubtitleId => state.track.subtitle.id;
  String get selectedVideoId => state.track.video.id;

  /// The few mpv property names the app reads, answered from Media3's state.
  Future<String> getProperty(String name) async {
    String s(String k) => _info[k] == null ? '' : '${_info[k]}';
    return switch (name) {
      'hwdec-current' => s('videoDecoder'),
      'current-vo' => 'Media3 SurfaceView',
      'file-format' => s('container'),
      'frame-drop-count' => s('dropped'),
      'decoder-frame-drop-count' => '0',
      'estimated-vf-fps' || 'container-fps' => s('fps'),
      'demuxer-cache-duration' => '${((_info['buffered'] as num? ?? 0) - (_info['position'] as num? ?? 0)) / 1000}',
      'sub-visibility' => _info['subsOff'] == true ? 'no' : 'yes',
      'sub-delay' => '$_subDelay',
      'sub-speed' => '$_subSpeed',
      'sub-scale' => '${_subStyle['scale'] ?? 1}',
      _ => '',
    };
  }

  double _subDelay = 0, _subSpeed = 1, _subPos = 100;

  /// Subtitles drawn by the app itself can be moved in time; those inside the film and styled ones (ASS) are
  /// ExoPlayer's.
  bool get canMoveSubtitle => state.track.subtitle.id == 'external';

  /// The mpv options about subtitles that mean something here.
  Future<void> setProperties(Map<String, String> values) async {
    double? number(String name) => double.tryParse(values[name] ?? '');
    final delay = number('sub-delay'), speed = number('sub-speed'), pos = number('sub-pos'), scale = number('sub-scale');
    if (scale != null) await setSubtitleStyle({..._subStyle, 'scale': scale});
    if (delay == null && speed == null && pos == null) return;
    _subDelay = delay ?? _subDelay;
    _subSpeed = speed ?? _subSpeed;
    _subPos = pos ?? _subPos;
    await _place();
  }

  Future<void> _place() async =>
      _call('subPlace', {'delayMs': (_subDelay * 1000).round(), 'speed': _subSpeed, 'pos': _subPos});

  // ---------------- media_kit API ----------------

  @override
  Future<void> open(Playable playable, {bool play = true}) async {
    if (playable is! Media) throw UnsupportedError('Media3: one file at a time');
    _forgetJump();
    await _call('open', {
      'url': playable.uri,
      'startMs': playable.start?.inMilliseconds ?? 0,
      'play': play,
      // the file's Dolby Vision record (lib/player/hdr), so the decoder choice does not depend on guesses
      'dv': playable.extras?['dv'],
      'dvLater': playable.extras?['dvLater'] == true,
    });
  }

  /// What was read from the header of the file that is being opened: its Dolby Vision record (null when it has none) and
  /// its pictures per second.
  Future<void> header({Map<String, Object?>? dolbyVision, double? fps}) async =>
      _call('header', {'dv': dolbyVision, 'fps': fps});

  @override
  Future<void> stop() async {
    _forgetJump();
    await _call('stop');
  }

  @override
  Future<void> play() async => _call('play');

  @override
  Future<void> pause() async => _call('pause');

  @override
  Future<void> playOrPause() async => state.playing ? pause() : play();

  @override
  Future<void> seek(Duration duration) => _seek(duration);

  /// To the very frame, however far away it is.
  Future<void> seekExactly(Duration duration) => _seek(duration, exact: true);

  /// Presses in quick succession become one jump: Media3 1.11 can stop for good when two follow each other within
  /// 150–400 ms and Dolby sound goes straight to the TV. The first goes out at once.
  static const _between = Duration(milliseconds: 450);
  Timer? _gate;
  ({Duration to, bool exact})? _next;

  /// Where the film was before the first of the jumps under way.
  Duration? _jumpedFrom;

  Future<void> _seek(Duration duration, {bool exact = false}) async {
    _jumpedFrom ??= state.position;
    // the progress bar, and the next press, go by the place the film is going to
    state = state.copyWith(position: duration);
    if (!positionController.isClosed) positionController.add(duration);
    _next = (to: duration, exact: exact);
    if (_gate == null) await _jump();
  }

  Future<void> _jump() async {
    final jump = _next;
    _gate = null;
    if (jump == null || _disposed) return;
    _next = null;
    _gate = Timer(_between, () => unawaited(_jump()));
    final rough = !jump.exact && (jump.to - (_jumpedFrom ?? jump.to)).abs() > PlayerHost.roughFrom;
    await _call('seek', {'ms': jump.to.inMilliseconds, 'rough': rough});
  }

  void _forgetJump() {
    _gate?.cancel();
    _gate = _jumpedFrom = null;
    _next = null;
  }

  @override
  Future<void> setVolume(double volume) async => _call('volume', {'value': volume});

  @override
  Future<void> setRate(double rate) async => _call('rate', {'value': rate});

  @override
  Future<void> setPitch(double pitch) async {}

  @override
  Future<void> setPlaylistMode(PlaylistMode playlistMode) async {}

  @override
  Future<void> setShuffle(bool shuffle) async {}

  @override
  Future<void> setAudioDevice(AudioDevice audioDevice) async {}

  @override
  Future<void> setVideoTrack(VideoTrack track) async {}

  @override
  Future<void> setAudioTrack(AudioTrack track) async {
    if (track.id == 'auto' || track.id == 'no') return;
    await _call('track', {'type': 'audio', 'id': track.id});
  }

  @override
  Future<void> setSubtitleTrack(SubtitleTrack track) async {
    if (track.id == 'no') {
      await _call('subOff');
    } else if (track.id == 'auto') {
      await _call('subAuto');
    } else if (track.uri) {
      await _showSubtitle(await _fetch(Uri.parse(track.id)), track);
    } else if (track.data) {
      await _showSubtitle(track.id, track);
    } else {
      await _call('track', {'type': 'text', 'id': track.id});
    }
  }

  static Future<String> _fetch(Uri uri) async {
    if (uri.isScheme('file')) return decodeSubtitle(await File.fromUri(uri).readAsBytes());
    final http = HttpClient()..connectionTimeout = const Duration(seconds: 15);
    try {
      final res = await (await http.getUrl(uri)).close();
      if (res.statusCode != 200) throw HttpException('HTTP ${res.statusCode}');
      final bytes = await res.expand((b) => b).toList().timeout(const Duration(seconds: 30));
      return decodeSubtitle(bytes);
    } finally {
      http.close(force: true);
    }
  }

  /// A subtitle that did not come with the film. ExoPlayer has to open the film again for another one, so it only gets
  /// those it draws better (ASS with its styles); the app draws the others ([readSubtitle], ExternalSubtitles.kt).
  Future<void> _showSubtitle(String text, SubtitleTrack track) async {
    if (text.contains('[Script Info]')) {
      final dir = Directory('${(await getTemporaryDirectory()).path}/media3_subs');
      await dir.create(recursive: true);
      final file = File('${dir.path}/${DateTime.now().microsecondsSinceEpoch}.ass');
      await file.writeAsString(text);
      await _call('addSub', {'uri': file.uri.toString(), 'label': track.title, 'lang': track.language, 'mime': 'text/x-ssa'});
      return;
    }
    final cues = readSubtitle(text);
    if (cues.isEmpty) return appLog('media3: no line in subtitle "${track.title}"');
    await _call('extSub', {
      'starts': Int64List.fromList([for (final c in cues) c.start.inMilliseconds]),
      'ends': Int64List.fromList([for (final c in cues) c.end.inMilliseconds]),
      'texts': [for (final c in cues) c.text],
      'top': [for (final c in cues) c.top],
      'label': track.title,
      'lang': track.language,
    });
  }

  /// mpv commands the app sends (subtitles on / off, earlier / later); others are not available in Media3.
  Future<bool> command(List<String> cmd) async {
    if (cmd.length >= 2 && cmd[0] == 'cycle' && cmd[1] == 'sub-visibility') {
      await _call(_info['subsOff'] == true ? 'subAuto' : 'subOff');
      return true;
    }
    if (cmd.length >= 3 && cmd[0] == 'add' && cmd[1] == 'sub-delay') {
      await setProperties({'sub-delay': '${_subDelay + (double.tryParse(cmd[2]) ?? 0)}'});
      return true;
    }
    return false;
  }

  /// Picture mode: 'fit' (contain), 'fill' (stretch), 'zoom' (cover).
  Future<void> setFit(String mode) async => _call('fit', {'mode': mode});

  Map<String, Object?> _subStyle = const {};

  /// Subtitle look for SRT / VTT (ASS keeps its own style).
  Future<void> setSubtitleStyle(Map<String, Object?> style) async {
    _subStyle = style;
    await _call('subStyle', style);
  }

  @override
  Future<Uint8List?> screenshot({String? format = 'image/jpeg', bool includeLibassSubtitles = false}) async => null;

  @override
  Future<int> get handle async => 0;

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _forgetJump();
    await _call('release');
    _disposed = true;
    if (identical(_active, this)) _active = null;
    await super.dispose();
  }
}
