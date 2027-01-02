import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState, WidgetsBinding;
import 'package:media_kit/generated/libmpv/bindings.dart' show mpv_event_id;
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:path_provider/path_provider.dart';

import '../util/log.dart';
import '../util/tv_mode.dart';
import 'hdr/renderer.dart';
import 'media3_player.dart';
import 'mpv_library.dart';
import 'player_settings.dart';
import 'subtitle_fonts.dart';
import 'tls_ca.dart';
import 'tv_playback_prefs.dart';

/// Font libass falls back to on Android, where there is no system fontconfig
/// (same approach and font as Fladder). Covers Vietnamese and CJK.
const libassAndroidFont = 'assets/fonts/DroidSansFallback.ttf';
const libassAndroidFontName = 'Droid Sans Fallback';

/// The single libmpv instance of the app, created on first playback and kept
/// for the app's lifetime (Fladder does the same). Creating and destroying the
/// video output per session is what broke rendering on Linux: tearing down
/// mpv's EGL context races Flutter's raster thread. Between sessions the
/// player is only stopped.
class PlayerHost {
  PlayerHost._(this.player, this.video);

  /// Android TV with Media3: the picture is under the Flutter surface, there is no texture.
  bool get isMedia3 => player.platform is Media3Player;

  final Player player;
  final VideoController? video;

  /// Track ids mpv actually selected (`aid`/`sid`/`vid`). `player.state.track`
  /// only reports "auto" until the user picks a track, so the UI uses these.
  final ValueNotifier<ActiveTracks> active = ValueNotifier(const ActiveTracks());

  /// mpv shows the first picture of a file, or the first one after a jump. Until then it only tells the place it is
  /// going to, as if it were there.
  Stream<void> get pictures => _pictures.stream;
  final _pictures = StreamController<void>.broadcast();

  /// Jumps longer than this need not end on the very frame asked for, the key frame before it is there much sooner.
  /// Shorter ones are exact: on a film with few key frames "10 seconds on" would end where it started.
  static const roughFrom = Duration(seconds: 60);

  Future<String> prop(String name) => player.prop(name);
  Future<List<String>> props(List<String> names) => player.props(names);

  static Future<PlayerHost>? _instance;

  /// Media3 (TV setting): a fresh player per session, released when it ends. libmpv: one shared
  /// instance for the app's lifetime (see above).
  static Future<PlayerHost> get() async {
    if (TvPlaybackPrefs.nativePlayer) return createMedia3();
    final host = _instance ??= _create();
    try {
      return await host;
    } catch (_) {
      if (identical(_instance, host)) _instance = null; // the next film tries again
      rethrow;
    }
  }

  /// Makes the shared player before a film needs it: loading libmpv, its fonts and its video output takes longer than
  /// opening the film. Not on a TV: Media3 makes one per film, and memory is short there. Not on iOS, where an app that
  /// dies with the new library loaded goes back to the old one ([MpvLibrary.opening]).
  static void warmUp() {
    if (_instance != null || isTvDevice || Platform.isIOS) return;
    final app = WidgetsBinding.instance.lifecycleState;
    if (app == AppLifecycleState.paused || app == AppLifecycleState.detached) return;
    get().then((_) {}, onError: (Object e) => appLog('player: $e'));
    WidgetsBinding.instance.scheduleFrame(); // the video output is made after the next one
  }

  @visibleForTesting
  static set shared(PlayerHost? host) {
    _instance = host == null ? null : Future.value(host);
    _made = host != null;
  }

  @visibleForTesting
  static Future<PlayerHost> createMedia3() async {
    final platform = Media3Player(
      options: {
        'matchFrameRate': TvPlaybackPrefs.matchFrameRate,
        'tunneling': TvPlaybackPrefs.tunneling,
        'bufferMb': PlayerSettings.bufferMb,
        'audioLang': PlayerSettings.audioLang,
        'subLang': PlayerSettings.subLang,
      },
    );
    final player = Player(platformPlayer: platform);
    final host = PlayerHost._(player, null);
    player.stream.track.listen(
      (t) => host.active.value = ActiveTracks(audio: t.audio.id, subtitle: t.subtitle.id, video: t.video.id),
    );
    appLog('player: media3 (picture under the Flutter UI)');
    return host;
  }

  /// The shared player if one was created (quitting must not start libmpv).
  static Future<PlayerHost>? get existing => _instance;

  /// It is there: until then there is nothing to stop.
  static bool _made = false;

  /// Before the app ends: stops what is loaded, but never waits long for it.
  static Future<void> stopForQuit() async {
    if (!_made) return;
    try {
      final host = await _instance?.timeout(const Duration(seconds: 1));
      await host?.player.stop().timeout(const Duration(seconds: 2));
    } catch (e) {
      appLog('quit: stop player: $e');
    }
  }

  /// TV decoding mode changed in settings: switch libmpv's decoder in place (takes effect from
  /// the next file), so no app restart is needed.
  static Future<void> applyDecodeMode() async {
    final pending = _instance;
    if (pending == null) return; // not created yet: _create() reads the setting
    final native = (await pending).player.platform;
    if (native is! NativePlayer) return;
    final hwdec = baseHwdec;
    await native.setProperty('hwdec', hwdec);
    appLog('player: decoding -> $hwdec');
  }

  /// What libmpv was asked to render with ("gpu-next" | "gpu"), from the setting + this device's history, and
  /// what is verified active once a picture is up. Android: the bundled build has libplacebo; Windows / Linux:
  /// the native Render API side reports whether the libmpv in use can (client API >= 2.7).
  static RendererState renderer = const RendererState(requested: 'gpu');

  /// Renderer to request for a desktop output created outside the main player. Multi-view runs 2–4 render contexts
  /// at once (unmeasured with libplacebo on integrated GPUs), so Auto keeps the legacy renderer there; an explicit
  /// "GPU Next" still wins.
  static String desktopRendererRequest({bool multiView = false}) {
    if (multiView && PlayerSettings.renderer == VideoRenderer.auto) return 'gpu';
    return resolveRenderer(PlayerSettings.renderer, supported: true, failedBefore: PlayerSettings.gpuNextFailed);
  }
  /// A per-file gpu-next (HDR / Dolby Vision on Android) is being set up: its init errors count towards switching
  /// gpu-next off on this device, and [onGpuNextFailed] puts the playing file back on the legacy renderer at once.
  static bool perFileGpuNextStarting = false;
  static void Function()? onGpuNextFailed;

  /// Android: the system has taken the hardware decoder away.
  static void Function()? onDecoderLost;

  static bool get rendererManaged => Platform.isAndroid || Platform.isWindows || Platform.isLinux || MpvLibrary.next;

  /// mpv opens its own video output (`--vo`): Android surface, iOS layers. Desktop renders into a texture.
  static bool get ownsVo => Platform.isAndroid || MpvLibrary.next;

  /// The bundled Android libmpv always has libplacebo: a file that needs gpu-next (Dolby Vision profile 5) gets it
  /// for that file only, even when the setting keeps the legacy renderer for everything else. iOS: the whole run.
  static bool get gpuNextAvailable => ownsVo && !PlayerSettings.gpuNextFailed;

  /// The decoding mode the app runs libmpv in when no file asks otherwise (same value everywhere).
  static String get baseHwdec => MpvLibrary.next
      ? 'videotoolbox'
      : TvPlaybackPrefs.zeroCopy
      ? 'mediacodec,mediacodec-copy'
      : (TvPlaybackPrefs.available ? 'mediacodec-copy' : 'auto-safe');

  /// mpv options that follow the app's settings: written when the player is created and again for every session.
  static Map<String, String> userOptions() {
    // TV boxes have little RAM (onn 4K: 2 GB, shared with the web page): a smaller cache
    // still holds 30-60 s of 1080p and keeps Android from killing the app
    final mb = PlayerSettings.effectiveBufferMb;
    return {
      'demuxer-max-bytes': '${mb}M',
      'demuxer-max-back-bytes': '${(mb / 3).round().clamp(8, 160)}M',
      // Prefer Vietnamese, then English, for embedded tracks.
      'slang': PlayerSettings.mpvLangs(PlayerSettings.subLang),
      'alang': PlayerSettings.mpvLangs(PlayerSettings.audioLang, audio: true),
    };
  }

  /// How FFmpeg connects (not on Windows, where mpv uses curl).
  ///
  /// `tcp_nodelay`: otherwise a request waits until the server has confirmed the handshake, and a server may put that
  /// off for 40 ms. `initial_request_size` (FFmpeg 9, unknown to older ones): only the beginning of the film is asked for
  /// at first, so that the same connection serves for the table of key frames and for the place it is resumed at, instead
  /// of a new one each time. [plain]: without that, for a film that could not be opened.
  static String connections({bool plain = false}) =>
      plain ? 'tcp_nodelay=1' : 'tcp_nodelay=1,initial_request_size=524288,short_seek_size=524288';

  /// Five minutes of film ahead are plenty. Without a limit mpv fetches all of it as fast as the line allows (the disk
  /// cache counts nothing towards demuxer-max-bytes), and while it does, a jump waits for what is still on its way.
  static const cacheSecs = '300';

  static Future<PlayerHost> _create() async {
    final watch = Stopwatch()..start();
    MpvLibrary.ensureInitialized();
    // files mpv reads once a film is open: made ready beside it
    final fonts = SubtitleFonts.prepare(), cacheFolder = _cacheFolder();
    final certificates = ownsVo ? TlsCa.prepare() : Future<String?>.value();
    final player = Player(
      configuration: const PlayerConfiguration(
        title: 'TorBox STRM',
        libass: true,
        libassAndroidFont: libassAndroidFont,
        libassAndroidFontName: libassAndroidFontName,
        bufferSize: 64 * 1024 * 1024,
        logLevel: MPVLogLevel.warn,
      ),
    );
    final zeroCopy = TvPlaybackPrefs.zeroCopy;
    // media_kit already runs mpv with gpu-context=android / opengl-es; its default hwdec (auto-safe)
    // ends up as mediacodec-copy. Zero-copy asks for mediacodec first, as mpv-android does.
    // Android "Tự động": the legacy renderer for ordinary (SDR) files, gpu-next switched on per file for HDR / Dolby
    // Vision ([PlaybackController._applyDecodeFor]). Desktop picks the renderer once, when the output is created.
    final request = !rendererManaged
        ? 'gpu'
        : MpvLibrary.direct
        ? LayerVideoController.direct
        : Platform.isAndroid && PlayerSettings.renderer == VideoRenderer.auto
        ? 'gpu'
        : desktopRendererRequest();
    renderer = RendererState(requested: request);
    final rendererTarget = player.platform;
    if (!ownsVo && rendererManaged && rendererTarget is NativePlayer) {
      // read by the native Render API code when the output is created (before VideoController below)
      await rendererTarget.setProperty('user-data/torbox/renderer-request', request);
    }
    // Android and iOS' newer libmpv drive mpv with --vo; desktop keeps media_kit's `libmpv` output and picks the renderer
    // through the Render API. Other platforms are untouched.
    final vo = ownsVo ? request : null;
    final video = VideoController(
      player,
      configuration: zeroCopy
          ? VideoControllerConfiguration(vo: vo, hwdec: 'mediacodec,mediacodec-copy')
          : VideoControllerConfiguration(vo: vo, enableHardwareAcceleration: true),
    );
    appLog(
      'player: renderer=$request (setting ${PlayerSettings.renderer.name}), ${zeroCopy ? 'zero-copy decoding (mediacodec)' : 'gpu output'}'
      '${TvPlaybackPrefs.matchFrameRate ? ', frame-rate matching' : ''}',
    );
    final host = PlayerHost._(player, video);
    // libmpv's own warnings and errors (video output, decoder, network) into the app log: a black
    // picture with sound, or a stall, is explained there. Repeats are dropped, at most 300 lines a run.
    var mpvLines = 0;
    var voFailures = 0;
    var firstFrame = false;
    player.stream.width.listen((w) {
      if ((w ?? 0) > 0) firstFrame = true;
    });
    String? lastMpv;
    player.stream.log.listen((l) {
      final line = 'mpv ${l.level} ${l.prefix}: ${l.text.trim()}';
      if (Platform.isAndroid && line.contains('Released state')) onDecoderLost?.call();
      if (line == lastMpv || mpvLines >= 300) return;
      lastMpv = line;
      mpvLines++;
      appLog(line);
      // Only a renderer that never started counts: the same init error twice before the first picture. Surface
      // re-creation (PiP, rotation) or a later shader error must not switch the renderer off for good.
      final starting = (renderer.requested != 'gpu' && !firstFrame) || perFileGpuNextStarting;
      if (starting && l.level == 'error' && l.text.contains('selected video_out')) {
        if (++voFailures >= 2 && !PlayerSettings.gpuNextFailed) {
          PlayerSettings.gpuNextFailed = true;
          unawaited(PlayerSettings.save());
          appLog(
            'player: ${renderer.requested} không khởi tạo được 2 lần: dùng GPU cũ '
            '(${Platform.isIOS ? 'từ lần mở app sau' : 'ngay cho file này, và từ nay ở chế độ Tự động'})',
          );
          onGpuNextFailed?.call();
        }
      }
    });
    final native = player.platform;
    if (native is NativePlayer) native.roughFrom = roughFrom;
    final fontsDir = await fonts;
    if (native is NativePlayer && fontsDir != null) await native.setProperty('sub-fonts-dir', fontsDir);
    if (native is NativePlayer && ownsVo) {
      // libmpv (mpv 0.42 / FFmpeg 9) verifies HTTPS certificates: give its TLS library a CA bundle (neither Android nor
      // iOS lets it read the system store). Without one every
      // https link fails, so fall back to no verification (the behaviour of the older libmpv) rather than no playback.
      final ca = await certificates;
      if (ca != null) {
        await native.setProperty('tls-ca-file', ca);
        await native.setProperty('tls-verify', 'yes');
      } else {
        await native.setProperty('tls-verify', 'no');
      }
      appLog('player: tls ${ca != null ? 'verify (cacert.pem)' : 'không kiểm chứng chỉ'}');
    }
    final cacheDir = await cacheFolder;
    if (native is NativePlayer && cacheDir != null) {
      // mpv's disk cache ("Failed to create file cache" on Android and Windows): a folder the app may write to
      try {
        // mpv 0.39+: demuxer-cache-dir (cache-dir is the old, deprecated name)
        try {
          await native.setProperty('demuxer-cache-dir', cacheDir);
        } catch (_) {
          await native.setProperty('cache-dir', cacheDir);
        }
      } catch (e) {
        appLog('player: cache dir: $e');
      }
    }
    if (native is NativePlayer) {
      final hz = TvPlaybackPrefs.displayRefreshRate();
      await native.setProperties({
        // Same network/cache tuning Fladder uses for direct HTTP playback.
        'force-seekable': 'yes',
        'cache': 'yes',
        'network-timeout': '60',
        'stream-buffer-size': '4M',
        'stream-lavf-o': connections(),
        // iOS takes the chip away from an app that leaves the screen: a few failed frames then are no reason to decode
        // the rest of the film with the CPU
        if (MpvLibrary.next) 'hwdec-software-fallback': '32',
        ...userOptions(),
        if (hz > 0) 'display-fps-override': hz.toStringAsFixed(3),
        // TV boxes have weak GPUs (Mi Box S: Mali-450): mpv's light rendering, as its "fast" profile.
        // High-quality scalers, debanding and dithering cost GPU time and look the same on a TV.
        if (isTvDevice) ...const {
          'scale': 'bilinear',
          'dscale': 'bilinear',
          'cscale': 'bilinear',
          'dither-depth': 'no',
          'deband': 'no',
          'correct-downscaling': 'no',
          'linear-downscaling': 'no',
          'sigmoid-upscaling': 'no',
          'hdr-compute-peak': 'no',
        },
        // When the cache runs dry, wait for a few seconds of data before playing on: one longer
        // wait instead of a stop every second on a link that is barely fast enough.
        'cache-pause-wait': '3',
        'cache-secs': cacheSecs,
        'demuxer-readahead-secs': '60',
        // Subtitles may use the black bars mpv draws around the picture (setPictureMode), ASS too.
        'sub-use-margins': 'yes',
        'sub-ass-force-margins': 'yes',
        if (defaultTargetPlatform == TargetPlatform.android) ...const {
          'ao': 'audiotrack',
          // DTS-HD Master Audio: decode only its DTS core. The lossless extension is decoded on the
          // CPU and is too heavy for TV boxes with small cores (onn 4K: 4x Cortex-A35), which made
          // picture and sound stutter although the video decoder kept up. Through TV / monitor
          // speakers the core sounds the same.
          'ad-lavc-o': 'core_only=1',
        },
      });
      await native.observeProperty('aid', (v) async => host.active.value = host.active.value.copyWith(audio: v));
      await native.observeProperty('sid', (v) async => host.active.value = host.active.value.copyWith(subtitle: v));
      await native.observeProperty('vid', (v) async => host.active.value = host.active.value.copyWith(video: v));
      await native.observeEvent(mpv_event_id.MPV_EVENT_PLAYBACK_RESTART, (_) async => host._pictures.add(null));
    }
    appLog('player: ready after ${watch.elapsedMilliseconds} ms');
    _made = true;
    return host;
  }

  static Future<String?> _cacheFolder() async {
    try {
      final dir = Directory('${(await getTemporaryDirectory()).path}${Platform.pathSeparator}mpv-cache');
      return (await dir.create(recursive: true)).path;
    } catch (e) {
      appLog('player: cache dir: $e');
      return null;
    }
  }
}

extension PlayerProps on Player {
  /// libmpv property (or the Media3 equivalent), '' when unknown.
  Future<String> prop(String name) async {
    final n = platform;
    if (n is Media3Player) return n.getProperty(name);
    if (n is! NativePlayer) return '';
    try {
      return await n.getProperty(name);
    } catch (_) {
      return '';
    }
  }

  /// mpv options; Media3 takes those about subtitles.
  Future<void> setProps(Map<String, String> values) async {
    final n = platform;
    if (n is Media3Player) await n.setProperties(values);
    if (n is NativePlayer) await n.setProperties(values);
  }

  /// False for subtitles that cannot be moved in time: on Media3, those inside the film and styled ones.
  bool get canMoveSubtitle {
    final n = platform;
    return n is! Media3Player || n.canMoveSubtitle;
  }

  /// Several at once, in the order asked: one round trip to mpv instead of one each.
  Future<List<String>> props(List<String> names) => Future.wait(names.map(prop));
}

class ActiveTracks {
  const ActiveTracks({this.audio = 'no', this.subtitle = 'no', this.video = 'no'});
  final String audio;
  final String subtitle;
  final String video;

  ActiveTracks copyWith({String? audio, String? subtitle, String? video}) =>
      ActiveTracks(audio: audio ?? this.audio, subtitle: subtitle ?? this.subtitle, video: video ?? this.video);

  static bool _real(String id) => id != 'no' && id != 'auto' && id.isNotEmpty;

  AudioTrack? audioOf(Tracks t) => _real(audio) ? t.audio.where((x) => x.id == audio).firstOrNull : null;
  SubtitleTrack? subtitleOf(Tracks t) => _real(subtitle) ? t.subtitle.where((x) => x.id == subtitle).firstOrNull : null;
  VideoTrack? videoOf(Tracks t) => _real(video) ? t.video.where((x) => x.id == video).firstOrNull : null;
}
