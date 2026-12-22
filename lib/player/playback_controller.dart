import 'dart:io';
import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart';
import 'package:path_provider/path_provider.dart';
import 'package:media_kit_video/media_kit_video.dart';
// ignore: implementation_imports
import 'package:media_kit_video/src/video_controller/android_video_controller/real.dart' show AndroidVideoController;

import '../bridge.dart';
import '../util/tv_mode.dart';
import 'hdr/dovi_config.dart';
import '../cast/dlna/session.dart';
import 'hdr/hdr_pipeline.dart';
import 'hdr/hdr_service.dart';
import 'hdr/renderer.dart';
import 'media3_player.dart';
import 'mpv_library.dart';
import 'real_tracks.dart';
import 'subtitle_style.dart';
import 'tls_ca.dart';
import 'player_settings.dart';
import 'series_tracks.dart';
import 'watch_sync.dart';
import 'subtitle_fonts.dart';
import 'tv_playback_prefs.dart';
import '../util/log.dart';
import '../util/format.dart';

typedef ProgressCallback = void Function(String key, Duration position, Duration duration);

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

  static Future<PlayerHost>? _instance;

  /// Media3 (TV setting): a fresh player per session, released when it ends. libmpv: one shared
  /// instance for the app's lifetime (see above).
  static Future<PlayerHost> get() {
    if (TvPlaybackPrefs.nativePlayer) return _createMedia3();
    return _instance ??= _create();
  }

  static Future<PlayerHost> _createMedia3() async {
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

  /// Before the app ends: stops what is loaded, but never waits long for it.
  static Future<void> stopForQuit() async {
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

  static bool get _rendererManaged => Platform.isAndroid || Platform.isWindows || Platform.isLinux || MpvLibrary.next;

  /// mpv opens its own video output (`--vo`): Android surface, iOS Metal layer. Desktop renders into a texture.
  static bool get _ownsVo => Platform.isAndroid || MpvLibrary.next;

  /// The bundled Android libmpv always has libplacebo: a file that needs gpu-next (Dolby Vision profile 5) gets it
  /// for that file only, even when the setting keeps the legacy renderer for everything else. iOS: the whole run.
  static bool get _gpuNextAvailable => _ownsVo && !PlayerSettings.gpuNextFailed;

  /// The decoding mode the app runs libmpv in when no file asks otherwise (same value everywhere).
  static String get baseHwdec => MpvLibrary.next
      ? 'videotoolbox'
      : TvPlaybackPrefs.zeroCopy
      ? 'mediacodec,mediacodec-copy'
      : (TvPlaybackPrefs.available ? 'mediacodec-copy' : 'auto-safe');

  static Future<PlayerHost> _create() async {
    MpvLibrary.ensureInitialized();
    final fontsDir = await SubtitleFonts.prepare();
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
    final request = !_rendererManaged
        ? 'gpu'
        : Platform.isAndroid && PlayerSettings.renderer == VideoRenderer.auto
        ? 'gpu'
        : desktopRendererRequest();
    renderer = RendererState(requested: request);
    final rendererTarget = player.platform;
    if (!_ownsVo && _rendererManaged && rendererTarget is NativePlayer) {
      // read by the native Render API code when the output is created (before VideoController below)
      await rendererTarget.setProperty('user-data/torbox/renderer-request', request);
    }
    // Android and iOS' GPU Next drive mpv with --vo; desktop keeps media_kit's `libmpv` output and picks the renderer
    // through the Render API. Other platforms are untouched.
    final vo = _ownsVo ? request : null;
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
      if (line == lastMpv || mpvLines >= 300) return;
      lastMpv = line;
      mpvLines++;
      appLog(line);
      // Only a renderer that never started counts: the same init error twice before the first picture. Surface
      // re-creation (PiP, rotation) or a later shader error must not switch the renderer off for good.
      final starting = (renderer.requested == 'gpu-next' && !firstFrame) || perFileGpuNextStarting;
      if (starting && l.level == 'error' && l.text.contains('selected video_out')) {
        if (++voFailures >= 2 && !PlayerSettings.gpuNextFailed) {
          PlayerSettings.gpuNextFailed = true;
          unawaited(PlayerSettings.save());
          appLog('player: gpu-next không khởi tạo được 2 lần: dùng GPU cũ (ngay cho file này, và từ nay ở chế độ Tự động)');
          onGpuNextFailed?.call();
        }
      }
    });
    final native = player.platform;
    if (native is NativePlayer && fontsDir != null) await native.setProperty('sub-fonts-dir', fontsDir);
    if (native is NativePlayer && _ownsVo) {
      // libmpv (mpv 0.42 / FFmpeg 9) verifies HTTPS certificates: give its TLS library a CA bundle (neither Android nor
      // iOS lets it read the system store). Without one every
      // https link fails, so fall back to no verification (the behaviour of the older libmpv) rather than no playback.
      final ca = await TlsCa.prepare();
      if (ca != null) {
        await native.setProperty('tls-ca-file', ca);
        await native.setProperty('tls-verify', 'yes');
      } else {
        await native.setProperty('tls-verify', 'no');
      }
      appLog('player: tls ${ca != null ? 'verify (cacert.pem)' : 'không kiểm chứng chỉ'}');
    }
    if (native is NativePlayer) {
      // mpv's disk cache ("Failed to create file cache" on Android and Windows): a folder the app may write to
      try {
        final cacheDir = Directory('${(await getTemporaryDirectory()).path}${Platform.pathSeparator}mpv-cache');
        await cacheDir.create(recursive: true);
        // mpv 0.39+: demuxer-cache-dir (cache-dir is the old, deprecated name)
        try {
          await native.setProperty('demuxer-cache-dir', cacheDir.path);
        } catch (_) {
          await native.setProperty('cache-dir', cacheDir.path);
        }
      } catch (e) {
        appLog('player: cache dir: $e');
      }
    }
    if (native is NativePlayer) {
      // Same network/cache tuning Fladder uses for direct HTTP playback.
      await native.setProperty('force-seekable', 'yes');
      await native.setProperty('cache', 'yes');
      // TV boxes have little RAM (onn 4K: 2 GB, shared with the web page): a smaller cache
      // still holds 30-60 s of 1080p and keeps Android from killing the app
      final mb = PlayerSettings.effectiveBufferMb;
      await native.setProperty('demuxer-max-bytes', '${mb}M');
      await native.setProperty('demuxer-max-back-bytes', '${(mb / 3).round().clamp(8, 160)}M');
      await native.setProperty('network-timeout', '60');
      await native.setProperty('stream-buffer-size', '4M');
      final hz = TvPlaybackPrefs.displayRefreshRate();
      if (hz > 0) await native.setProperty('display-fps-override', hz.toStringAsFixed(3));
      if (isTvDevice) {
        // TV boxes have weak GPUs (Mi Box S: Mali-450): mpv's light rendering, as its "fast" profile.
        // High-quality scalers, debanding and dithering cost GPU time and look the same on a TV.
        for (final (k, v) in const [
          ('scale', 'bilinear'),
          ('dscale', 'bilinear'),
          ('cscale', 'bilinear'),
          ('dither-depth', 'no'),
          ('deband', 'no'),
          ('correct-downscaling', 'no'),
          ('linear-downscaling', 'no'),
          ('sigmoid-upscaling', 'no'),
          ('hdr-compute-peak', 'no'),
        ]) {
          await native.setProperty(k, v);
        }
      }
      // When the cache runs dry, wait for a few seconds of data before playing on: one longer
      // wait instead of a stop every second on a link that is barely fast enough.
      await native.setProperty('cache-pause-wait', '3');
      await native.setProperty('demuxer-readahead-secs', '60');
      // Subtitles may use the black bars mpv draws around the picture (setPictureMode), ASS too.
      await native.setProperty('sub-use-margins', 'yes');
      await native.setProperty('sub-ass-force-margins', 'yes');
      // Prefer Vietnamese, then English, for embedded tracks.
      await native.setProperty('slang', PlayerSettings.mpvLangs(PlayerSettings.subLang));
      await native.setProperty('alang', PlayerSettings.mpvLangs(PlayerSettings.audioLang, audio: true));
      if (defaultTargetPlatform == TargetPlatform.android) {
        await native.setProperty('ao', 'audiotrack');
        // DTS-HD Master Audio: decode only its DTS core. The lossless extension is decoded on the
        // CPU and is too heavy for TV boxes with small cores (onn 4K: 4x Cortex-A35), which made
        // picture and sound stutter although the video decoder kept up. Through TV / monitor
        // speakers the core sounds the same.
        await native.setProperty('ad-lavc-o', 'core_only=1');
      }
      await native.observeProperty('aid', (v) async => host.active.value = host.active.value.copyWith(audio: v));
      await native.observeProperty('sid', (v) async => host.active.value = host.active.value.copyWith(subtitle: v));
      await native.observeProperty('vid', (v) async => host.active.value = host.active.value.copyWith(video: v));
    }
    return host;
  }
}

/// Player core for one playback session on the shared [PlayerHost].
///
/// It only knows URLs, positions and tracks. It does not know about WebView,
/// the TorBox library model or Jellyfin. The UI listens to [player] streams
/// and to the notifiers below.
/// Messages between the player and the page that opened it. The page does
/// every authenticated call (subtitle list and content, progress).
class PageLink {
  PageLink({required this.incoming, required this.send, this.synced = false});

  /// What [parsePlayerMessage] made of the page's messages.
  final Stream<Object> incoming;

  /// The player reports to the server itself (page gave a token): the page only updates its view.
  final bool synced;

  /// Sends an event to `window.TorBoxStrmBridge.event(...)`.
  final Future<void> Function(Map<String, Object?> event) send;

  void progress(String key, Duration position, Duration duration) => send({
    'type': 'progress',
    'key': key,
    'pos': position.inMilliseconds / 1000,
    'dur': duration.inMilliseconds / 1000,
    'synced': synced,
  });

  void closed(String key) => send({'type': 'closed', 'key': key});
}

class PlaybackController {
  PlaybackController({required this.request, required this.onProgress, this.page});

  final PlayRequest request;
  final ProgressCallback onProgress;
  final PageLink? page;

  /// Subtitles the server offers for the current file (AIOStreams, uploads…).
  final ValueNotifier<List<ServerSubtitle>> serverSubtitles = ValueNotifier(const []);

  /// Id of the server subtitle currently shown, and the mpv track ids that
  /// server subtitles were loaded into (hidden from the embedded list).
  final ValueNotifier<String?> serverSubtitleId = ValueNotifier(null);
  final Set<String> _serverTitles = {};
  String? _serverTitle;

  /// Online subtitle search (OpenSubtitles, SubDL…) for the current file.
  final ValueNotifier<SubtitleSearchState> search = ValueNotifier(const SubtitleSearchState());

  /// Subtitle languages configured on the server, used as search defaults.
  List<String> subtitleLanguages = const ['vi', 'en'];

  /// Shown briefly by the UI ("Đã bật phụ đề …").
  final ValueNotifier<String?> notice = ValueNotifier(null);

  late final PlayerHost _host;
  Player get player => _host.player;
  VideoController? get video => _host.video;
  bool get isMedia3 => _host.isMedia3;
  ValueListenable<ActiveTracks> get active => _host.active;

  /// Index of the item currently playing in [request.queue].
  final ValueNotifier<int> index = ValueNotifier(0);

  /// User-facing error. Playback is stopped while this is non-null.
  final ValueNotifier<String?> error = ValueNotifier(null);

  /// True while the stable link is being reopened (expired CDN link, network change).
  final ValueNotifier<bool> recovering = ValueNotifier(false);

  /// HDR10 / Dolby Vision decision for the file now playing (lib/player/hdr); null until the file is open.
  final ValueNotifier<HdrPlan?> hdrPlan = ValueNotifier(null);
  DoviConfig? _dovi;
  DeviceHdrCaps _caps = const DeviceHdrCaps.unknown();
  /// Per-file hwdec override set by [_applyDecodeFor] ('no' | 'mediacodec-copy'); null = base mode.
  String? _hwdecOverride;

  /// iOS: media-kit's libmpv makes VideoToolbox hand 10-bit video over as 8-bit BGRA (OpenGL ES cannot map its
  /// 10-bit buffers), so mpv's renderer never sees the PQ / BT.2020 signal and cannot tone-map: washed-out HDR.
  /// For such a file VideoToolbox decodes to P010 and the frames are copied to mpv ([_iosTenBit]); if that still
  /// comes out as BGRA, ffmpeg decodes it ([_iosSoftware]). Both are per file.
  bool _iosTenBit = false;
  bool _iosSoftware = false;

  /// The decoder in its base mode keeps HDR frames away from mpv's renderer (Android zero-copy, iOS with the old library).
  static bool get _decoderHidesHdr => MpvLibrary.iosLegacy || TvPlaybackPrefs.zeroCopy;
  PlayerEngine get _engine => isMedia3 ? PlayerEngine.media3 : PlayerEngine.mpv;

  final List<StreamSubscription<Object?>> _subs = [];

  /// Reports the real player state straight to the server (page sent `watch`); null on old pages.
  late final WatchSync? _sync = request.watch == null
      ? null
      : WatchSync(request.watch!, client: watchClient(tv: isTvDevice), title: request.title, poster: request.poster);
  String? _syncKey;
  Timer? _seekReport;

  /// Whether this player reports progress itself (the page then only updates its view).
  bool get syncsDirectly => _sync != null;
  Timer? _progressTimer;
  Timer? _stallTimer;
  Duration _lastPosition = Duration.zero;
  Duration _lastDuration = Duration.zero;
  int _retries = 0;
  int _openGeneration = 0;
  bool _disposed = false;
  bool _initialized = false;

  bool get initialized => _initialized;

  QueueItem get current => request.queue[index.value];

  /// What is playing now, from where it is, for "Phát lên TV (DLNA)": with the subtitle that is on and the others
  /// that can be picked on the TV remote (server ones are fetched through the page when picked).
  DlnaMedia dlnaMedia() {
    final item = current;
    final now = player.state.position;
    final key = item.key;
    final link = page;
    final subs = [
      for (final s in [...serverSubtitles.value, ...localSubtitles.value])
        DlnaSubtitle(id: s.id, label: s.label, text: _subTexts[s.id] ?? _localTexts[s.id]),
    ];
    final onId = serverSubtitleId.value;
    final on = onId == null ? null : subs.where((s) => s.id == onId).firstOrNull;
    Future<String?> fetch(DlnaSubtitle sub) async {
      if (link == null) return null;
      final got = link.incoming
          .where((m) => m is SubtitleText && m.key == key && m.id == sub.id)
          .cast<SubtitleText>()
          .first
          .timeout(const Duration(seconds: 25));
      await link.send({'type': 'subGet', 'key': key, 'id': sub.id, 'lang': '', 'label': sub.label});
      try {
        return (await got).text;
      } on Object {
        return null;
      }
    }

    return DlnaMedia(
      subtitles: subs,
      current: on,
      fetch: fetch,
      key: item.key,
      url: _urlOverride[item.key] ?? item.url,
      title: item.title,
      subtitle: item.subtitle?.url,
      start: now > Duration.zero ? now : _lastPosition,
      mid: item.mid,
      spec: item.spec,
      watch: request.watch,
      poster: request.poster,
    );
  }
  bool get hasNext => index.value + 1 < request.queue.length;
  bool get hasPrevious => index.value > 0;

  /// Audio / subtitle chosen by hand earlier in this show (series_tracks.dart).
  SeriesTrackChoice? _series;
  bool _seriesSubDone = false;
  String get _group => request.group ?? '';

  Future<void> init() async {
    _series = await SeriesTrackChoice.load(_group);
    _host = await PlayerHost.get();
    final native = player.platform;
    if (native is NativePlayer) {
      // Per-file subtitle delay must not leak into the next session.
      await native.setProperty('sub-delay', '0');
      await native.setProperty('sub-speed', '1');
      await native.setProperty('sub-visibility', 'yes');
      // settings may have changed since the shared player was created
      final mb = PlayerSettings.effectiveBufferMb;
      await native.setProperty('demuxer-max-bytes', '${mb}M');
      await native.setProperty('demuxer-max-back-bytes', '${(mb / 3).round().clamp(8, 160)}M');
      await native.setProperty('slang', PlayerSettings.mpvLangs(PlayerSettings.subLang));
      await native.setProperty('alang', PlayerSettings.mpvLangs(PlayerSettings.audioLang, audio: true));
    }
    // The shared player keeps its speed; every session starts at 1×.
    await player.setRate(1.0);
    if (native is NativePlayer) {}
    // Controls are visible when the player opens.
    await raiseSubtitles(true);
    await SubtitleStyle.current.apply(player);

    _subs
      // picture size known / changed: the bottom of the picture inside mpv's frame moves (letterbox)
      ..add(player.stream.videoParams.listen((_) {
        if (_padAspect != null) unawaited(_applySubtitlePosition());
      }))
      ..add(
        player.stream.position.listen((p) {
          // a jump (seek / chapter): report once it settles, not on every step
          final jump = (p - _lastPosition).inMilliseconds.abs() > 4000;
          _lastPosition = p;
          if (jump && _lastDuration > Duration.zero) {
            _seekReport?.cancel();
            _seekReport = Timer(const Duration(milliseconds: 1500), () => reportProgress(force: true));
          }
        }),
      )
      ..add(
        player.stream.duration.listen((d) {
          if (d > Duration.zero) _lastDuration = d;
          if (d > Duration.zero && !_loadedLogged) {
            _loadedLogged = true;
            _scaleResume(d);
            appLog('play: file opened after $_t');
            if (!_fileLoaded.isCompleted) _fileLoaded.complete(true);
            unawaited(_readChapters());
          }
        }),
      )
      ..add(
        player.stream.playing.listen((playing) {
          _sync?.setPlaying(playing && !player.state.buffering);
          if (!playing) reportProgress(force: true);
        }),
      )
      ..add(player.stream.duration.listen(_checkPlaceholder))
      ..add(player.stream.buffering.listen(_onBuffering))
      ..add(player.stream.error.listen(_onError))
      ..add(
        player.stream.completed.listen((done) {
          if (done && error.value == null) _onCompleted();
        }),
      );
    final link = page;
    if (link != null) _subs.add(link.incoming.listen(_onPageMessage));
    // nhịp đồng bộ khi đang phát (máy chủ chịu tải nhẹ: ~3 request / phút / người xem)
    _progressTimer = Timer.periodic(const Duration(seconds: 20), (_) {
      if (player.state.playing) reportProgress();
    });
    unawaited(WatchSync.flush());

    index.value = request.index;
    _initialized = true;
    await _open(start: request.start);
  }

  /// Nguồn addon trả video báo lỗi ngắn (StremThru "No Matching File", ~30 giây) khi gói không có đúng tập: coi là lỗi
  /// để màn lỗi hiện nút Đổi bản / nguồn. Chỉ áp cho bản phát từ addon (link không phải /s/ của server).
  void _checkPlaceholder(Duration d) {
    if (_disposed || d <= Duration.zero || d >= const Duration(seconds: 60)) return;
    final key = current.key;
    // bản phát từ addon: không phải link /s/ của server (file trong thư viện) — kể cả bản đổi sang trong trình phát
    final url = _urlOverride[key] ?? current.url;
    if (url.path.contains('/s/')) return;
    appLog('play: addon video only ${d.inSeconds}s — treated as "no matching file"');
    unawaited(player.pause());
    error.value = 'Nguồn này không có đúng file phim (addon chỉ trả video báo lỗi ${d.inSeconds} giây). Bấm "Đổi bản / nguồn" để chọn bản khác.';
  }

  /// Another version / source picked in the player for a file (key → url); the file keeps its key, so progress and
  /// "Xem tiếp" stay on the library entry.
  final Map<String, Uri> _urlOverride = {};

  /// Other versions of the file being played and other sources for the same movie / episode (asked from the page).
  final ValueNotifier<Alternatives?> alternatives = ValueNotifier(null);
  final ValueNotifier<bool> alternativesLoading = ValueNotifier(false);

  Future<void> requestAlternatives() async {
    final link = page;
    if (link == null) return _say('Không hỏi được máy chủ (chưa có trang web)');
    alternatives.value = null;
    alternativesLoading.value = true;
    await link.send({'type': 'alts', 'key': current.key});
    Timer(const Duration(seconds: 40), () {
      if (!_disposed && alternativesLoading.value) {
        alternativesLoading.value = false;
        alternatives.value = Alternatives(key: current.key, message: 'Máy chủ không trả lời, thử lại sau.');
      }
    });
  }

  String? _pendingAltLabel;

  /// Plays another version / source in place of the current file, from about the same position.
  Future<void> pickAlternative(AltOption o) async {
    if (o.library && o.url != null) return _switchTo(o.url!, o.label);
    final link = page;
    if (link == null || o.token == null) return;
    _pendingAltLabel = o.label;
    _say('Đang lấy link nguồn khác…');
    await link.send({'type': 'altPick', 'key': current.key, 'token': o.token, 'label': o.label});
  }

  Future<void> _switchTo(Uri url, String label) async {
    // sau lỗi phát, player có thể đã về 0: dùng vị trí cuối cùng còn biết
    final now = player.state.position;
    final pos = now > Duration.zero ? now : _lastPosition;
    _urlOverride[current.key] = url;
    appLog('play: switch source -> $label at ${pos.inSeconds}s');
    _say('Chuyển sang: $label');
    await _open(start: pos > const Duration(seconds: 3) ? pos - const Duration(seconds: 2) : Duration.zero);
  }

  Future<void> _open({Duration start = Duration.zero}) async {
    final generation = ++_openGeneration;
    final item = current;
    error.value = null;
    _lastPosition = start;
    _lastDuration = Duration.zero;
    // một phiên phát cho mỗi file (mở lại sau lỗi vẫn là phiên cũ)
    if (_syncKey != item.key) {
      _syncKey = item.key;
      _sync?.begin(item.key);
    }
    // The server answers `/s/<key>` with a fresh 302 to the TorBox CDN, so
    // reopening this URL is also how an expired CDN link is renewed.
    // Opening (or reopening after an error) drops every external subtitle
    // track in mpv, so the server subtitle state starts over each time.
    final reopenLocal = _localKey == item.key ? serverSubtitleId.value : null;
    if (_localKey != item.key) {
      _localKey = item.key;
      localSubtitles.value = const [];
      _localTexts.clear();
    }
    serverSubtitles.value = const [];
    serverSubtitleId.value = null;
    stopTranslation();
    // timing fix belongs to the previous file's subtitle
    await _resetSyncFor(null);
    chapterCount.value = 0;
    if (search.value.key != item.key) search.value = const SubtitleSearchState();
    _serverTitle = null;
    _serverTitles.clear();
    // Ask the page for this file's subtitles (list + the one to turn on, the
    // same choice the web player would make) while mpv opens the file; it
    // answers with subs/subText, which wait for the file before loading.
    final link = page;
    if (link != null) unawaited(link.send({'type': 'subs', 'key': item.key}));
    _watch
      ..reset()
      ..start();
    _loadedLogged = _playingLogged = false;
    _waitSince = null;
    _waits = 0;
    if (!_fileLoaded.isCompleted) _fileLoaded.complete(false);
    _fileLoaded = Completer<bool>();
    appLog('play: open "${item.title}"${start > Duration.zero ? ' at ${start.inSeconds}s' : ''}');
    final url = _urlOverride[item.key] ?? item.url;
    _seriesSubDone = false;
    _iosTenBit = _iosSoftware = false;
    // HDR10 / Dolby Vision: the file's own metadata decides the pipeline before the decoder is chosen
    final hdr = await HdrService.preflight(
      key: '${item.key}|${_urlOverride[item.key] ?? ''}',
      url: url,
      engine: _engine,
      zeroCopy: _decoderHidesHdr,
      gpuNext: PlayerHost._gpuNextAvailable,
      metal: MpvLibrary.next,
    );
    if (_disposed || generation != _openGeneration) return;
    _dovi = hdr.dovi;
    _caps = hdr.caps;
    hdrPlan.value = hdr.plan;
    if (hdr.plan.blocked) {
      appLog('hdr: không phát: ${hdr.plan.fallbackReason}');
      unawaited(player.stop());
      error.value = '${hdr.plan.fallbackReason} Bấm "Đổi bản / nguồn" để chọn bản khác.';
      return;
    }
    await _applyDecodeFor(hdr.plan);
    await player.open(
      Media(
        url.toString(),
        start: start > Duration.zero ? start : null,
        extras: {if (hdr.dovi != null) 'dv': hdr.dovi!.toMap()},
      ),
    );
    unawaited(_applySeries(generation));
    if (!isMedia3 && _dovi == null && HdrService.enabled) unawaited(_dvEarly(generation));
    // Reopened after an error with a device subtitle on: load it again.
    final local = localSubtitles.value.where((l) => l.id == reopenLocal).firstOrNull;
    if (local != null) unawaited(selectLocalSubtitle(local));
    final sub = item.subtitle;
    if (sub == null) return;
    // External subtitles can only be added once the file is loaded.
    try {
      await player.stream.duration.firstWhere((d) => d > Duration.zero).timeout(const Duration(seconds: 45));
    } on TimeoutException {
      return;
    }
    if (_disposed || generation != _openGeneration) return;
    await player.setSubtitleTrack(SubtitleTrack.uri(sub.url.toString(), title: sub.label, language: sub.language));
  }

  /// Time since the current file was opened, for the log (where does startup time go).
  final Stopwatch _watch = Stopwatch();
  bool _loadedLogged = false;

  /// Completes when the file opened by the latest [_open] is loaded (true), or
  /// false when another open replaced it. The shared player still reports the
  /// previous file's duration until then, so it cannot be used as the signal.
  Completer<bool> _fileLoaded = Completer<bool>();
  bool _playingLogged = false;
  String get _t => '${_watch.elapsedMilliseconds} ms';

  /// Start of the current wait for data during playback (not the initial load).
  DateTime? _waitSince;
  int _waits = 0;

  /// libmpv property (or the Media3 equivalent), '' when unknown. Used by the diagnostics overlay.
  Future<String> prop(String name) => _prop(name);

  Future<String> _prop(String name) async {
    final n = player.platform;
    if (n is Media3Player) return n.getProperty(name);
    if (n is! NativePlayer) return '';
    try {
      return await n.getProperty(name);
    } catch (_) {
      return '';
    }
  }

  /// Download speed now, the file's average bitrate and seconds buffered: tells a slow
  /// link (speed below bitrate, cache at 0) from a slow decoder.
  Future<String> _netStats() async {
    final speed = double.tryParse(await _prop('cache-speed')) ?? 0; // bytes/s
    final size = double.tryParse(await _prop('file-size')) ?? 0;
    final dur = double.tryParse(await _prop('duration')) ?? 0;
    final cached = double.tryParse(await _prop('demuxer-cache-duration')) ?? 0;
    final rate = size > 0 && dur > 0 ? size * 8 / dur / 1e6 : 0.0;
    return 'tải ${(speed * 8 / 1e6).toStringAsFixed(1)} Mbit/s · phim ${rate.toStringAsFixed(1)} Mbit/s'
        ' · đệm ${cached.toStringAsFixed(0)} s';
  }

  String? _voOverride;

  /// gpu-next for this file: Dolby Vision profile 5 always (only libplacebo shows it right); HDR10 / HLG (and Dolby
  /// Vision played as its HDR base layer) when the setting is "Tự động", for libplacebo's tone mapping. SDR files keep
  /// the legacy renderer. Not when gpu-next already failed to start on this device.
  bool _needsGpuNext(HdrPlan plan) {
    if (!Platform.isAndroid || !PlayerHost._gpuNextAvailable) return false;
    if (plan.forceSoftwareDecode) return true;
    final hdr = plan.baseLayer == BaseLayer.hdr10 || plan.baseLayer == BaseLayer.hlg;
    return hdr && PlayerSettings.renderer == VideoRenderer.auto;
  }

  /// Render options changed for the current file, with the values they had before (restored afterwards).
  final Map<String, String> _renderSaved = {};

  /// 4K Dolby Vision through gpu-next on a phone: the decoder keeps up but presenting does not (display drops).
  /// Light rendering for that file, as mpv's `fast` profile: plain bilinear downscaling of the 4K picture instead of
  /// linear-light / anti-aliased passes, and no per-frame peak detection (the Dolby Vision RPU already carries the
  /// scene brightness). Colour handling (reshaping, tone and gamut mapping) is unchanged.
  static const _lightRender = {
    'dscale': 'bilinear',
    'correct-downscaling': 'no',
    'linear-downscaling': 'no',
    'sigmoid-upscaling': 'no',
    'hdr-compute-peak': 'no',
    'allow-delayed-peak-detect': 'yes',
  };

  Future<void> _setLightRender(bool on) async {
    final n = player.platform;
    if (n is! NativePlayer || on == _renderSaved.isNotEmpty) return;
    if (on) {
      for (final e in _lightRender.entries) {
        _renderSaved[e.key] = await _prop(e.key);
        await n.setProperty(e.key, e.value);
      }
      appLog('player: kết xuất nhẹ cho file này (${_lightRender.keys.join(', ')})');
    } else {
      for (final e in _renderSaved.entries) {
        if (e.value.isNotEmpty) await n.setProperty(e.key, e.value);
      }
      _renderSaved.clear();
    }
  }

  /// Per-file video output (media_kit keeps it across surface re-creation); null = the app's renderer.
  Future<void> _setVoOverride(String? vo) async {
    if (vo == _voOverride) return;
    final c = video == null ? null : await video!.platform.future;
    if (c is! AndroidVideoController) return;
    if (vo == 'gpu-next') {
      PlayerHost.perFileGpuNextStarting = true;
      PlayerHost.onGpuNextFailed = () => unawaited(_setVoOverride(null));
      Timer(const Duration(seconds: 10), () => PlayerHost.perFileGpuNextStarting = false);
    }
    await c.setVoOverride(vo);
    _voOverride = vo;
    appLog('player: vo=${vo ?? 'mặc định'} cho file này');
  }

  /// mpv with zero-copy MediaCodec cannot tone-map (the renderer never sees the PQ frames, so HDR looks
  /// washed out): copy mode for HDR files. [HdrPlan.forceCopyDecode] says when.
  Future<void> _applyDecodeFor(HdrPlan plan) async {
    final n = player.platform;
    if (n is! NativePlayer) return;
    // Desired per-file override (null = the app's base mode). One state, set every time, so a software-decoded
    // file followed by an HDR10 one (copy) or a plain one (base) can never leave the wrong decoder behind.
    final String? want;
    if (MpvLibrary.iosLegacy) {
      want = _iosSoftware
          ? 'no'
          : (plan.forceCopyDecode || _iosTenBit)
          ? 'videotoolbox-copy'
          : null;
    } else {
      want = plan.forceSoftwareDecode
          ? 'no'
          : (plan.forceCopyDecode && TvPlaybackPrefs.zeroCopy)
          ? 'mediacodec-copy'
          : null;
    }
    // Dolby Vision profile 5 is reshaped by libplacebo: gpu-next for this file when the app runs the legacy renderer.
    // Decided from what the app *asked* libmpv for (the setting), not from the last verified vo: a previous file's
    // per-file gpu-next must not make the next one skip it.
    await _setVoOverride(_needsGpuNext(plan) && PlayerHost.renderer.requested != 'gpu-next' ? 'gpu-next' : null);
    await _setLightRender(plan.pipeline == Pipeline.dolbyVisionConvert);
    if (want == _hwdecOverride) return;
    // read when the decoder is (re)created, so before hwdec
    if (MpvLibrary.iosLegacy) await n.setProperty('videotoolbox-format', want == 'videotoolbox-copy' ? 'p010' : 'no');
    await n.setProperty('hwdec', want ?? PlayerHost.baseHwdec);
    _hwdecOverride = want;
    if (want != null) {
      final why = MpvLibrary.iosLegacy
          ? (want == 'no' ? 'VideoToolbox không trả P010' : 'VideoToolbox trả P010 để mpv ánh xạ tông')
          : (want == 'no' ? 'gpu-next cần RPU từ ffmpeg' : 'zero-copy không ánh xạ tông được');
      appLog('hdr: hwdec=$want cho ${plan.source} ($why)');
    }
  }

  /// iOS, once the first picture is up: VideoToolbox frames that arrive as BGRA are a 10-bit stream whose colour
  /// signal is hidden from mpv (see [_iosTenBit]). Restarts the decoder one step further (P010 copy, then software)
  /// and plans again with the real signal. True when it took over [_hdrAfterLoad].
  Future<bool> _iosUnhideTenBit() async {
    if (!MpvLibrary.iosLegacy || isMedia3 || _iosSoftware) return false;
    Future<bool> hidden() async {
      if (!(await _prop('hwdec-current')).startsWith('videotoolbox')) return false;
      return (await _prop('video-params/pixelformat')).startsWith('bgr') ||
          (await _prop('video-params/hw-pixelformat')).startsWith('bgr');
    }

    if (!await hidden()) return false;
    final generation = _openGeneration;
    if (_iosTenBit || _hwdecOverride == 'videotoolbox-copy') {
      _iosSoftware = true;
    } else {
      _iosTenBit = true;
    }
    appLog('hdr: iOS: video 10-bit đang ra BGRA 8-bit → ${_iosSoftware ? 'giải mã mềm' : 'VideoToolbox P010'}');
    await _applyDecodeFor(hdrPlan.value ?? const HdrPlan(pipeline: Pipeline.standard, source: 'SDR', output: 'SDR'));
    // the decoder restarts at the current position (may refetch over the network): wait for its first frame
    for (var i = 0; i < 100; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
      if (_disposed || generation != _openGeneration) return true;
      // a real software format: not the old frames (`videotoolbox` / `bgr*`), not the gap while the decoder restarts
      final fmt = await _prop('video-params/pixelformat');
      if (fmt.isNotEmpty && fmt != 'videotoolbox' && !fmt.startsWith('bgr')) break;
    }
    await _hdrAfterLoad();
    return true;
  }

  /// The container probe before opening missed (slow first byte): as soon as mpv has read the tracks, before the first
  /// frame is decoded, look at the Dolby Vision profile it reports and switch decoder / renderer then, instead of
  /// after the first picture (green flash, decoder restarted mid-GOP).
  Future<void> _dvEarly(int generation) async {
    for (var i = 0; i < 300; i++) {
      if (_disposed || generation != _openGeneration || _dovi != null) return;
      if ((await _prop('current-tracks/video/id')).isNotEmpty) {
        final profile = int.tryParse(await _prop('current-tracks/video/dolby-vision-profile'));
        if (profile == null || profile <= 0) return;
        _dovi = DoviConfig(
          profile: profile,
          level: int.tryParse(await _prop('current-tracks/video/dolby-vision-level')) ?? 0,
        );
        final plan = planHdr(
          engine: _engine,
          device: _caps,
          dovi: _dovi,
          zeroCopy: _decoderHidesHdr,
          gpuNext: PlayerHost._gpuNextAvailable,
          metal: MpvLibrary.next,
        );
        appLog('hdr: mpv báo Dolby Vision P$profile ngay khi mở track → $plan');
        hdrPlan.value = plan;
        if (plan.forceSoftwareDecode || plan.forceCopyDecode) await _applyDecodeFor(plan);
        return;
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
  }

  /// Once the picture is up the decoder reports the colour signal: plain HDR10 / HLG (no Dolby Vision
  /// record) is only known now. Re-plans with it and logs the result.
  Future<void> _hdrAfterLoad() async {
    if (!HdrService.enabled || _disposed) return;
    if (await _iosUnhideTenBit()) return;
    final p = player.platform;
    final Transfer transfer;
    String? primaries;
    if (p is Media3Player) {
      final input = p.hdr['input'];
      transfer = transferFromMpv(input is Map ? input['transfer'] as String? : null);
      primaries = input is Map ? input['primaries'] as String? : null;
    } else {
      transfer = transferFromMpv(await _prop('video-params/gamma'));
      primaries = await _prop('video-params/primaries');
      if (_dovi == null) {
        // The container probe before opening can time out (slow first byte, no Range): mpv's demuxer reports the
        // Dolby Vision profile of the track itself, so a P5 file is still recognised and switched to the
        // reshaping path instead of staying green / purple.
        final profile = int.tryParse(await _prop('current-tracks/video/dolby-vision-profile'));
        if (profile != null && profile > 0) {
          _dovi = DoviConfig(
            profile: profile,
            level: int.tryParse(await _prop('current-tracks/video/dolby-vision-level')) ?? 0,
          );
          appLog('hdr: mpv báo Dolby Vision P$profile (probe trước khi mở không đọc được)');
        }
      }
    }
    final plan = planHdr(
      engine: _engine,
      device: _caps,
      dovi: _dovi,
      signal: VideoSignal(transfer: transfer, primaries: primaries),
      zeroCopy: _decoderHidesHdr,
      gpuNext: PlayerHost._gpuNextAvailable,
      metal: MpvLibrary.next,
    );
    if (_disposed) return;
    await _verifyRenderer();
    hdrPlan.value = plan;
    appLog('hdr: $plan');
    // Idempotent: only changes what differs (plain HDR10 is only known now, so its gpu-next switch happens here).
    if (!isMedia3) await _applyDecodeFor(plan);
  }

  /// Reads what libmpv is really rendering with (never trusts the request) and logs it once per change.
  Future<void> _verifyRenderer() async {
    final p = player.platform;
    if (p is! NativePlayer || !PlayerHost._rendererManaged) return;
    String active;
    String note = '';
    // A per-file vo (Dolby Vision P5) is not the app's renderer: do not record it as the verified one.
    if (_voOverride != null) return;
    if (PlayerHost._ownsVo) {
      active = await _prop('current-vo'); // mpv reports the selected vo for the --vo path
      if (active.isEmpty) return;
    } else {
      active = await _prop('user-data/torbox/renderer');
      note = await _prop('user-data/torbox/renderer-note');
      if (active.isEmpty) return;
    }
    final prev = PlayerHost.renderer;
    final next = prev.verified(active, note);
    if (prev.active != next.active) appLog('player: $next');
    PlayerHost.renderer = next;
  }

  /// Rows for the diagnostics overlay: the signal, the Dolby Vision record, the display, the decision.
  Future<List<(String, String)>> hdrRows() async {
    final plan = hdrPlan.value;
    if (plan == null) return const [];
    final p = player.platform;
    String signal;
    if (p is Media3Player) {
      final i = p.hdr['input'];
      final m = i is Map ? i : const {};
      String v(String k) => m[k] == null ? '?' : '${m[k]}';
      signal =
          'màu ${v('primaries')} · truyền ${v('transfer')} · ${v('range')} · ${v('bitDepth')} bit'
          '${m['maxCll'] != null ? ' · MaxCLL ${m['maxCll']} MaxFALL ${m['maxFall']}' : ''}';
    } else {
      final peak = await _prop('video-params/sig-peak');
      signal =
          'màu ${await _prop('video-params/primaries')} · ma trận ${await _prop('video-params/colormatrix')}'
          ' · truyền ${await _prop('video-params/gamma')} · ${await _prop('video-params/colorlevels')}'
          ' · ${await _prop('video-params/pixelformat')}${peak.isNotEmpty ? ' · đỉnh $peak' : ''}';
    }
    final d = _dovi;
    final c = _caps;
    final dvNote = p is Media3Player ? '${p.hdr['dvNote'] ?? ''}' : '';
    final tone = p is Media3Player
        ? 'hệ thống (compositor/màn hình)'
        : '${await _prop('tone-mapping')} · target-trc ${await _prop('target-trc')} · peak ${await _prop('hdr-compute-peak')}';
    return [
      if (PlayerHost._rendererManaged)
        ('Bộ kết xuất', '${PlayerHost.renderer} · cài đặt ${PlayerSettings.renderer.label}'
            ' · vo ${await _prop('current-vo')} · mpv ${await _prop('mpv-version')}'),
      ('HDR', '${plan.source} → ${plan.output}'),
      ('Đường phát', '${plan.pipeline.name}${plan.reason.isEmpty ? '' : ' · ${plan.reason}'}'),
      if (plan.fallbackReason != null) ('Dự phòng', plan.fallbackReason!),
      if (d != null)
        (
          'Dolby Vision',
          '${d.label} lv${d.level} · compat ${d.blCompat ?? '?'} · lớp nền ${plan.baseLayer.name}'
              ' · RPU ${d.rpuPresent ? 'có' : 'không'} · EL ${d.elPresent ? 'có' : 'không'}',
        ),
      if (dvNote.isNotEmpty) ('Giải mã DV', dvNote),
      ('Tín hiệu', signal),
      ('Ánh xạ tông', tone),
      if (p is! Media3Player)
        (
          'Bộ kết xuất',
          'vo ${await _prop('current-vo')} · hwdec ${await _prop('hwdec-current')}'
              ' · ma trận ${await _prop('video-params/colormatrix')}',
        ),
      if (c.known)
        (
          'Thiết bị HDR',
          'màn ${[if (c.displayHdr10) 'HDR10', if (c.displayHlg) 'HLG', if (c.displayHdr10Plus) 'HDR10+', if (c.displayDolbyVision) 'DV'].join('/')}'
              '${c.displayHdr ? '' : 'SDR'}'
              ' · decoder DV ${c.dvDecoderProfiles.isEmpty ? '—' : 'P${c.dvDecoderProfiles.join(',P')}'}'
              '${c.maxLuminance != null ? ' · ${c.maxLuminance!.round()} nit' : ''}',
        ),
      if (p is Media3Player) ('Giải mã', p.hdr['software'] == true ? 'phần mềm' : 'phần cứng'),
    ];
  }

  Future<void> _logStream() async {
    final codec = await _prop('video-codec');
    final w = await _prop('width'), h = await _prop('height');
    final hw = await _prop('hwdec-current');
    appLog('play: ${w}x$h $codec · giải mã ${hw.isEmpty || hw == 'no' ? 'mềm' : hw} · ${await _netStats()}');
  }

  void _onBuffering(bool buffering) {
    // thời gian xem thực không tính lúc chờ dữ liệu
    _sync?.setPlaying(!buffering && player.state.playing);
    _stallTimer?.cancel();
    if (!buffering && !_playingLogged && player.state.duration > Duration.zero) {
      _playingLogged = true;
      appLog('play: picture after $_t');
      unawaited(_logStream());
      unawaited(_hdrAfterLoad());
      unawaited(_matchFrameRate());
    } else if (_playingLogged) {
      if (buffering) {
        _waitSince ??= DateTime.now();
      } else if (_waitSince != null) {
        final ms = DateTime.now().difference(_waitSince!).inMilliseconds;
        _waitSince = null;
        _waits++;
        unawaited(_netStats().then((n) => appLog('play: waited for data $ms ms (lần $_waits) · $n')));
      }
    }
    if (!buffering) {
      if (recovering.value) recovering.value = false;
      return;
    }
    // A CDN link that expires mid-stream usually shows up as an endless stall
    // rather than an error. Reopen the stable link at the same position.
    _stallTimer = Timer(const Duration(seconds: 30), () {
      if (player.state.buffering && error.value == null) _recover('stall');
    });
  }

  void _onError(String message) {
    debugPrint('mpv error: $message');
    if (message.startsWith('DOLBY_VISION_UNSUPPORTED')) {
      // Media3Host.kt backstop: the file's profile has no usable decoder / base layer here
      recovering.value = false;
      error.value =
          'Dolby Vision không hiển thị đúng màu trên thiết bị này (${message.substring(message.indexOf(':') + 1).trim()}). '
          'Bấm "Đổi bản / nguồn" để chọn bản HDR10 hoặc SDR.';
      return;
    }
    final lower = message.toLowerCase();
    final fatal =
        lower.contains('failed to open') ||
        lower.contains('loading failed') ||
        lower.contains('http error') ||
        lower.contains('403') ||
        lower.contains('404') ||
        lower.contains('410') ||
        lower.contains('timed out') ||
        lower.contains('network');
    if (!fatal) return;
    if (_retries < 2) {
      _recover(message);
    } else {
      _fail(message);
    }
  }

  Future<void> _recover(String reason) async {
    if (_disposed) return;
    _retries++;
    recovering.value = true;
    debugPrint('reopening ${current.key} at $_lastPosition ($reason)');
    await Future<void>.delayed(const Duration(milliseconds: 1500));
    if (_disposed) return;
    await _open(start: _lastPosition);
  }

  void _fail(String message) {
    recovering.value = false;
    final lower = message.toLowerCase();
    if (lower.contains('404')) {
      error.value = 'File không còn trên TorBox (404).';
    } else if (lower.contains('403') || lower.contains('410')) {
      error.value = 'Link phát đã hết hạn hoặc bị từ chối.';
    } else if (lower.contains('unrecognized file format') || lower.contains('no video or audio')) {
      error.value = 'Định dạng file này không phát được trên thiết bị.';
    } else if (lower.contains('failed to open') || lower.contains('network') || lower.contains('timed out')) {
      error.value = 'Không mở được link phát. Kiểm tra mạng hoặc thử lại sau ít phút.';
    } else {
      error.value = 'Không phát được: $message';
    }
  }

  Future<void> retry() async {
    _retries = 0;
    await _open(start: _lastPosition);
  }

  void _onCompleted() {
    reportProgress(force: true, state: 'ended');
    if (hasNext && PlayerSettings.autoNext) next();
  }

  Future<void> playAt(int i) async {
    if (i < 0 || i >= request.queue.length || i == index.value) return;
    reportProgress(force: true, state: 'stopped');
    _retries = 0;
    index.value = i;
    await _open();
  }

  Future<void> next() => playAt(index.value + 1);
  Future<void> previous() => playAt(index.value - 1);

  void _onPageMessage(Object message) {
    if (_disposed) return;
    if (message is SubtitleList) {
      if (message.key != current.key) return;
      appLog('subs: list (${message.list.length}) after $_t');
      serverSubtitles.value = message.list;
      if (message.languages.isNotEmpty) subtitleLanguages = message.languages;
      translateTarget.value = message.translateTarget;
      final prefer = message.byId(message.preferId);
      if (message.autoId == null) {
        // lựa chọn đã nhớ cho bộ này thắng gợi ý tự động của trang
        final mode = _series?.sub;
        if (mode == 'server' && _pickSeriesServer(message.list)) return;
        if (mode == 'off' || mode == 'embedded') return;
        if (prefer != null) _maybeUsePreferred(prefer);
      }
    } else if (message is Alternatives) {
      if (message.key != current.key) return;
      alternativesLoading.value = false;
      alternatives.value = message;
    } else if (message is AltUrl) {
      if (message.key != current.key) return;
      final u = message.url;
      if (u == null) {
        _say('Không dùng được nguồn này: ${message.error}');
      } else {
        unawaited(_switchTo(u, message.label.isNotEmpty ? message.label : (_pendingAltLabel ?? 'nguồn khác')));
      }
    } else if (message is SubtitleSearch) {
      if (message.key != current.key) return;
      search.value = SubtitleSearchState(
        key: message.key,
        results: message.results,
        note: message.note,
        languages: message.languages,
      );
    } else if (message is SubtitleText) {
      if (message.key != current.key) return;
      _loadServerSubtitle(message);
    } else if (message is SubtitleTranslation) {
      if (message.key != current.key) return;
      unawaited(_onTranslation(message));
    } else if (message is SubtitleSync) {
      if (message.key != current.key) return;
      unawaited(_onSync(message));
    }
  }

  // ---------------- per-show audio / subtitle memory ----------------

  List<SubtitleTrack> get _embeddedSubs =>
      player.state.tracks.realSubtitles.where((t) => !isServerTrack(t.id)).toList();

  /// Viewer picked an audio track in the sheet: remember it for this show.
  void rememberAudio(AudioTrack t) {
    final all = SeriesTrackChoice.realAudio(player.state.tracks);
    _saveSeries((_series ?? const SeriesTrackChoice()).copyWith(
      audio: true, audioLang: t.language, audioTitle: t.title, audioIndex: all.indexWhere((a) => a.id == t.id).clamp(0, 99)));
  }

  void rememberSubtitleOff() => _saveSeries((_series ?? const SeriesTrackChoice()).copyWith(subtitle: true, sub: 'off'));

  void rememberEmbeddedSubtitle(SubtitleTrack t) {
    final list = _embeddedSubs;
    _saveSeries((_series ?? const SeriesTrackChoice()).copyWith(
      subtitle: true, sub: 'embedded', subLang: t.language, subTitle: t.title, subIndex: list.indexWhere((x) => x.id == t.id).clamp(0, 99)));
  }

  void rememberServerSubtitle(ServerSubtitle s) => _saveSeries(
      (_series ?? const SeriesTrackChoice()).copyWith(subtitle: true, sub: 'server', subLang: s.language, serverLabel: s.label));

  void _saveSeries(SeriesTrackChoice c) {
    if (_group.isEmpty) return;
    _series = c;
    unawaited(SeriesTrackChoice.save(_group, c));
  }

  /// After the file is loaded: the audio / embedded subtitle remembered for this show.
  Future<void> _applySeries(int generation) async {
    final s = _series;
    if (s == null) return;
    try {
      if (!await _fileLoaded.future.timeout(const Duration(seconds: 45))) return;
    } on TimeoutException {
      return;
    }
    await Future<void>.delayed(const Duration(milliseconds: 600));
    if (_disposed || generation != _openGeneration) return;
    if (s.hasAudio) {
      final a = SeriesTrackChoice.pick(SeriesTrackChoice.realAudio(player.state.tracks), (t) => t.language, (t) => t.title,
          s.audioLang, s.audioTitle, s.audioIndex);
      if (a != null && a.id != _host.active.value.audio) {
        appLog('series: âm thanh theo bộ → ${a.language ?? ''} ${a.title ?? ''}');
        await player.setAudioTrack(a);
      }
    }
    switch (s.sub) {
      case 'off':
        _seriesSubDone = true;
        await player.setSubtitleTrack(SubtitleTrack.no());
      case 'embedded':
        final t = SeriesTrackChoice.pick(_embeddedSubs, (t) => t.language, (t) => t.title, s.subLang, s.subTitle, s.subIndex);
        if (t != null) {
          _seriesSubDone = true;
          appLog('series: phụ đề theo bộ → ${t.language ?? ''} ${t.title ?? ''}');
          await player.setSubtitleTrack(t);
        }
      case 'server':
        _pickSeriesServer(serverSubtitles.value);
    }
  }

  /// Server subtitle like the one chosen earlier in this show (same label, else same language).
  bool _pickSeriesServer(List<ServerSubtitle> list) {
    final s = _series;
    if (_seriesSubDone || s == null || s.sub != 'server' || list.isEmpty) return false;
    final usable = list.where((x) => !x.blocked).toList();
    final pick = usable.where((x) => x.label == s.serverLabel).firstOrNull ??
        usable.where((x) => SeriesTrackChoice.sameLang(x.language, s.subLang)).firstOrNull;
    if (pick == null) return false;
    _seriesSubDone = true;
    appLog('series: phụ đề máy chủ theo bộ → ${pick.label}');
    unawaited(selectServerSubtitle(pick));
    return true;
  }

  /// Turns on the suggested addon subtitle unless mpv already picked an
  /// embedded subtitle in the same language (mpv's `slang` runs on load).
  Future<void> _maybeUsePreferred(ServerSubtitle prefer) async {
    final generation = _openGeneration;
    if (player.state.duration <= Duration.zero) {
      try {
        await player.stream.duration.firstWhere((d) => d > Duration.zero).timeout(const Duration(seconds: 45));
      } on TimeoutException {
        return;
      }
    }
    await Future<void>.delayed(const Duration(milliseconds: 500));
    if (_disposed || generation != _openGeneration || serverSubtitleId.value != null) return;
    final embedded = _host.active.value.subtitleOf(player.state.tracks);
    final want = languageName(prefer.language);
    if (embedded != null && want.isNotEmpty && languageName(embedded.language) == want) return;
    await selectServerSubtitle(prefer);
  }

  Future<void> _loadServerSubtitle(SubtitleText sub) async {
    final generation = _openGeneration;
    // Subtitles can only be added once this file (not the previous one) is loaded.
    try {
      if (!await _fileLoaded.future.timeout(const Duration(seconds: 45))) return;
    } on TimeoutException {
      return;
    }
    if (_disposed || generation != _openGeneration) return;
    appLog('subs: "${sub.label}" loaded after $_t');
    stopTranslation();
    await _resetSyncFor(sub.id);
    // Tracks loaded from the server are recognised by their title.
    _serverTitle = sub.label;
    _serverTitles.add(sub.label);
    _subTexts[sub.id] = sub.text;
    await player.setSubtitleTrack(SubtitleTrack.data(sub.text, title: sub.label, language: sub.language));
    serverSubtitleId.value = sub.id;
    _say('Đã bật phụ đề: ${sub.label}');
  }

  Timer? _noticeTimer;

  /// Short message in the middle of the player (e.g. picture mode).
  void say(String message) => _say(message);

  void _say(String message) {
    if (_disposed) return;
    notice.value = message;
    _noticeTimer?.cancel();
    _noticeTimer = Timer(const Duration(seconds: 3), () {
      if (!_disposed) notice.value = null;
    });
  }

  SubtitleTrack? _trackById(String id) => player.state.tracks.subtitle.where((t) => t.id == id).firstOrNull;

  /// Track id mpv uses for the server subtitle on screen, if any.
  String? get serverSubtitleTrackId {
    final title = _serverTitle;
    if (title == null) return null;
    return player.state.tracks.subtitle.where((t) => t.title == title).lastOrNull?.id;
  }

  bool isServerTrack(String id) => _serverTitles.contains(_trackById(id)?.title);

  /// Searches online providers through the page (`/api/subs/search`).
  Future<void> searchOnline(String languages) async {
    final link = page;
    if (link == null) return;
    final key = current.key;
    search.value = SubtitleSearchState(key: key, loading: true, languages: languages);
    await link.send({'type': 'subSearch', 'key': key, 'langs': languages});
    // Providers can be slow; never leave the sheet spinning forever.
    Timer(const Duration(seconds: 40), () {
      if (_disposed) return;
      final now = search.value;
      if (now.loading && now.key == key) {
        search.value = SubtitleSearchState(
          key: key,
          note: 'Không nhận được kết quả, thử lại sau.',
          languages: languages,
        );
      }
    });
  }

  /// Subtitle files picked from the device during this session.
  final ValueNotifier<List<ServerSubtitle>> localSubtitles = ValueNotifier(const []);
  final Map<String, String> _localTexts = {};

  /// Text of every server / device subtitle loaded in this session (handed to "Phát lên TV").
  final Map<String, String> _subTexts = {};
  String? _localKey;

  /// Loads a subtitle file from the device (srt/ass/ssa/vtt).
  Future<void> loadLocalSubtitle(String name, List<int> bytes) async {
    final text = decodeSubtitle(bytes);
    final id = 'device:$name';
    _localTexts[id] = text;
    if (!localSubtitles.value.any((s) => s.id == id)) {
      localSubtitles.value = [...localSubtitles.value, ServerSubtitle(id: id, label: name, source: 'Trên máy')];
    }
    await _loadServerSubtitle(SubtitleText(key: current.key, id: id, label: name, text: text));
  }

  Future<void> selectLocalSubtitle(ServerSubtitle sub) async {
    final text = _localTexts[sub.id];
    if (text == null) return;
    await _loadServerSubtitle(SubtitleText(key: current.key, id: sub.id, label: sub.label, text: text));
  }

  /// Picks a server subtitle (the page fetches it and sends it back).
  Future<void> selectServerSubtitle(ServerSubtitle sub) async {
    final link = page;
    if (link == null) return;
    _say('Đang tải phụ đề…');
    await link.send({
      'type': 'subGet',
      'key': current.key,
      'id': sub.id,
      'lang': sub.language ?? '',
      'label': sub.label,
    });
  }

  /// Turns on a subtitle that came with the file (or its release).
  Future<void> selectEmbeddedSubtitle(SubtitleTrack t) async {
    await player.setSubtitleTrack(t);
    await _forgetServerSubtitle();
    // mpv only shows embedded events demuxed after the switch: an in-place seek brings back the line on screen now
    if (!t.uri) await player.seek(player.state.position);
  }

  Future<void> subtitlesOff() async {
    await player.setSubtitleTrack(SubtitleTrack.no());
    await _forgetServerSubtitle();
    await page?.send({'type': 'subOff', 'key': current.key});
  }

  /// No server / device subtitle on any more: its translation and timing go with it.
  Future<void> _forgetServerSubtitle() async {
    serverSubtitleId.value = null;
    stopTranslation();
    await _resetSyncFor(null);
  }

  // ---------------- live subtitle translation (server /api/subs/translate) ----------------

  /// Language the server translates subtitles into (null = admin has not turned it on).
  final ValueNotifier<String?> translateTarget = ValueNotifier(null);

  /// Progress of the running translation, null when none.
  final ValueNotifier<SubtitleTranslationState?> translation = ValueNotifier(null);
  Timer? _trTimer;
  int _trReq = 0;
  ServerSubtitle? _trSource;

  static const _trPrefix = 'tr:';

  /// The server / device subtitle on screen that can be translated (not a translation itself).
  ServerSubtitle? get translatableSubtitle {
    final id = serverSubtitleId.value;
    if (id == null || id.startsWith(_trPrefix)) return null;
    return _subById(id);
  }

  ServerSubtitle _subById(String id) =>
      [...localSubtitles.value, ...serverSubtitles.value, ...search.value.results].where((s) => s.id == id).firstOrNull ??
      ServerSubtitle(id: id, label: _serverTitle ?? 'Phụ đề', source: '');

  /// Subtitle whose timing applies to what is on screen: the server / device one, or the source of an AI translation.
  ServerSubtitle? get syncableSubtitle {
    final id = serverSubtitleId.value;
    if (id == null) return null;
    if (id.startsWith(_trPrefix)) return _trSource ?? _subById(id.substring(_trPrefix.length));
    return _subById(id);
  }

  /// Translates the subtitle on screen, the part being watched first; the track is reloaded as more lines arrive.
  Future<void> startTranslation() async {
    final src = translatableSubtitle;
    if (page == null || translateTarget.value == null) return;
    if (src == null) {
      _say('Chọn một phụ đề (máy chủ / trên máy) để dịch');
      return;
    }
    if (src.id.startsWith('device:') && _localTexts[src.id] == null) return;
    _trTimer?.cancel();
    _trSource = src;
    translation.value = SubtitleTranslationState(source: src, running: true);
    _say('Đang dịch nền — phụ đề gốc vẫn hiện, câu nào dịch xong sẽ thay dần');
    await _sendTranslation(first: true);
  }

  void stopTranslation() {
    _trTimer?.cancel();
    _trTimer = null;
    _trSource = null;
    _trReq++;
    translation.value = null;
  }

  /// Manual retry: the server drops the providers' cool-down and wakes the background translation.
  Future<void> retryTranslation() async {
    if (_trSource == null) return startTranslation();
    _trTimer?.cancel();
    await _sendTranslation(retry: true);
  }

  Future<void> _sendTranslation({bool first = false, bool retry = false}) async {
    final src = _trSource;
    final link = page;
    if (src == null || link == null || _disposed) return;
    final local = src.id.startsWith('device:');
    await link.send({
      'type': 'subTr',
      'key': current.key,
      'id': local ? '' : src.id,
      'lang': src.language ?? '',
      'at_ms': player.state.position.inMilliseconds,
      'have': first ? null : translation.value?.done,
      'req': ++_trReq,
      'label': src.label,
      if (retry) 'retry': true,
      if (local) 'text': _localTexts[src.id],
    });
  }

  Future<void> _onTranslation(SubtitleTranslation m) async {
    final src = _trSource;
    if (src == null || m.req != _trReq || _disposed) return;
    if (m.error.isNotEmpty && m.done == 0) {
      appLog('subs: translate failed: ${m.error}');
      translation.value = SubtitleTranslationState(source: src, error: m.error);
      _say('Không dịch được phụ đề: ${m.error}');
      return;
    }
    final srt = m.srt;
    if (srt != null) await _loadTranslated(src, srt);
    if (_trSource != src) return;
    final finished = m.total > 0 && m.done >= m.total;
    translation.value = SubtitleTranslationState(
      source: src,
      done: m.done,
      total: m.total,
      running: !finished && m.running,
      error: m.error,
      provider: m.provider,
      saved: m.saved != null,
    );
    if (finished) {
      _say(m.saved != null ? 'Đã dịch xong — lưu trong danh sách phụ đề để lần sau chọn ngay' : 'Đã dịch xong phụ đề');
      // the saved copy shows up in the list the next time the page sends it
      if (m.saved == null) {
        _trTimer?.cancel();
        _trTimer = Timer(const Duration(seconds: 5), () => unawaited(_sendTranslation()));
      }
    } else if (m.error.isEmpty || m.running) {
      // keep asking: the server translates ahead of the position sent with each poll (seeks included)
      _trTimer?.cancel();
      _trTimer = Timer(Duration(seconds: m.done == 0 ? 2 : 4), () => unawaited(_sendTranslation()));
    }
  }

  Future<void> _loadTranslated(ServerSubtitle src, String srt) async {
    final target = translateTarget.value ?? 'vi';
    final title = '${src.label} → ${languageName(target)} (AI)';
    final old = player.state.tracks.subtitle.where((t) => t.title == title).map((t) => t.id).toList();
    _serverTitle = title;
    _serverTitles.add(title);
    final id = '$_trPrefix${src.id}';
    _subTexts[id] = srt;
    await player.setSubtitleTrack(SubtitleTrack.data(srt, title: title, language: target));
    serverSubtitleId.value = id;
    // drop the previous copy so the track list does not grow with every update
    final n = player.platform;
    if (n is NativePlayer) {
      for (final o in old) {
        try {
          await n.command(['sub-remove', o]);
        } catch (_) {}
      }
    }
  }

  // ---------------- automatic subtitle timing (server /api/subs/sync) ----------------

  /// Progress / result of "Tự khớp thời gian", null when none for the subtitle on screen.
  final ValueNotifier<SubtitleSyncState?> sync = ValueNotifier(null);
  Timer? _syncTimer;
  int _syncReq = 0;
  ServerSubtitle? _syncSource;

  /// Source id whose timing fix is applied in mpv (sub-speed / sub-delay), to undo it on another subtitle.
  String? _syncApplied;

  /// Finds how far the subtitle on screen is off (against a subtitle shipped with the release, else the film's audio)
  /// and fixes it with mpv's sub-speed / sub-delay — the AI translation of the same subtitle follows.
  Future<void> startSync({bool audio = false}) async {
    final src = syncableSubtitle;
    if (page == null) return;
    if (src == null) {
      _say('Chọn một phụ đề của máy chủ hoặc trên máy để khớp (phụ đề trong file thường đã khớp)');
      return;
    }
    _syncTimer?.cancel();
    _syncSource = src;
    sync.value = SubtitleSyncState(source: src, state: 'running', step: 'Bắt đầu…');
    await _sendSync(audio: audio);
  }

  Future<void> _sendSync({bool audio = false}) async {
    final src = _syncSource;
    final link = page;
    if (src == null || link == null || _disposed) return;
    final local = src.id.startsWith('device:');
    await link.send({
      'type': 'subSync',
      'key': current.key,
      'id': local ? '' : src.id,
      'lang': src.language ?? '',
      'audio': audio,
      'req': ++_syncReq,
      if (local) 'text': _localTexts[src.id],
    });
    _syncAudio = audio;
  }

  bool _syncAudio = false;

  Future<void> _onSync(SubtitleSync m) async {
    final src = _syncSource;
    if (src == null || m.req != _syncReq || _disposed) return;
    if (m.state == 'running') {
      sync.value = SubtitleSyncState(source: src, state: 'running', step: m.step);
      _syncTimer?.cancel();
      _syncTimer = Timer(const Duration(seconds: 3), () => unawaited(_sendSync(audio: _syncAudio)));
      return;
    }
    if (m.state == 'error') {
      sync.value = SubtitleSyncState(source: src, state: 'error', error: m.error);
      _say('Không tự khớp được: ${m.error}');
      return;
    }
    await _applySync(src.id, m.scale, m.offset);
    sync.value = SubtitleSyncState(
      source: src,
      state: 'done',
      scale: m.scale,
      offset: m.offset,
      method: m.method,
      note: m.note,
      confident: m.confident,
    );
    final ms = m.offset.inMilliseconds;
    final sec = '${ms >= 0 ? '+' : '−'}${(ms.abs() / 1000).toStringAsFixed(1)} s';
    final fps = (m.scale - 1).abs() > 1e-6 ? ', chỉnh tốc độ ×${m.scale.toStringAsFixed(4)}' : '';
    _say('Đã khớp phụ đề: $sec$fps${m.confident ? '' : ' (chưa chắc — thử "Theo âm thanh")'}');
  }

  /// t' = scale·t + offset → mpv: sub-speed = scale, sub-delay = offset.
  Future<void> _applySync(String sourceId, double scale, Duration offset) async {
    final n = player.platform;
    if (n is! NativePlayer) return;
    await n.setProperty('sub-speed', scale.toStringAsFixed(6));
    await n.setProperty('sub-delay', (offset.inMilliseconds / 1000).toStringAsFixed(3));
    _syncApplied = sourceId;
  }

  /// Another subtitle (not the translation of the synced one) went on: drop the timing fix.
  Future<void> _resetSyncFor(String? newSourceId) async {
    if (_syncApplied == null || _syncApplied == newSourceId) return;
    _syncApplied = null;
    _syncTimer?.cancel();
    _syncSource = null;
    _syncReq++;
    sync.value = null;
    final n = player.platform;
    if (n is NativePlayer) {
      await n.setProperty('sub-speed', '1');
      await n.setProperty('sub-delay', '0');
    }
  }

  /// Lifts subtitles above the control panel while it is visible (Fladder does
  /// the same with its subtitle position calculator). Styled ASS keeps its own
  /// positioning, as mpv only moves it with sub-ass-override.
  Future<void> raiseSubtitles(bool raised) async {
    _subtitlesRaised = raised;
    await _applySubtitlePosition();
  }

  bool _subtitlesRaised = true;

  /// Picture mode. mpv's output always has the shape of the screen, and mpv itself fits ([panscan] 0), crops
  /// ([panscan] 1) or stretches the picture inside it: switching modes is a plain redraw, and the size of the output
  /// depends on the screen only, never on the mode.
  /// With the bars inside mpv's frame, subtitles can also be moved down into them.
  double? _padAspect;
  double _panscan = 0;
  bool _stretch = false;

  Future<void> setPictureMode(double? screenAspect, {double panscan = 0, bool stretch = false}) async {
    if (_disposed) return;
    final a = screenAspect == null || !screenAspect.isFinite || screenAspect <= 0 ? null : (screenAspect * 100).round() / 100;
    // the libmpv instance is shared between sessions: the first call always writes the mode of this one
    final mode = !_pictureModeSet || panscan != _panscan || stretch != _stretch;
    final size = a != _padAspect;
    if (!mode && !size) return;
    _pictureModeSet = true;
    _padAspect = a;
    _panscan = panscan;
    _stretch = stretch;
    try {
      final native = player.platform;
      if (mode && native is NativePlayer) {
        await native.setProperty('keepaspect', stretch ? 'no' : 'yes');
        await native.setProperty('panscan', '$panscan');
      }
      if (size) await video?.setPadAspect(a);
    } catch (e) {
      appLog('player: picture mode: $e');
    }
    await _applySubtitlePosition();
  }

  bool _pictureModeSet = false;

  /// Bottom edge of the picture inside mpv's frame, in % of the frame height (100 = no bars below).
  double get _pictureBottom {
    final a = _padAspect;
    final p = player.state.videoParams;
    final w = (p.rotate == 90 || p.rotate == 270) ? p.dh : p.dw;
    final h = (p.rotate == 90 || p.rotate == 270) ? p.dw : p.dh;
    if (_stretch || _panscan > 0) return 100; // the picture fills the frame
    if (a == null || w == null || h == null || w <= 0 || h <= 0) return 100;
    final video = w / h;
    if (a >= video - 0.01) return 100; // bars left / right only
    return 50 + 50 * (a / video);
  }

  Future<void> _applySubtitlePosition() async {
    if (_disposed) return;
    final native = player.platform;
    if (native is! NativePlayer) return;
    // sub-pos: 100 = bottom edge of mpv's frame. By default the line sits at the bottom of the picture
    // (above the controls while they are shown); moving it down goes into the black bar below the
    // picture ("Vừa màn hình") down to the bottom of the screen.
    final base = _pictureBottom;
    final pos = ((_subtitlesRaised ? base - 22 : base) - subOffset.value).clamp(0, 100).round();
    await native.setProperty('sub-pos', '$pos');
    // Second (bilingual) line sits just above the main one.
    try {
      await native.setProperty('secondary-sub-pos', '${(pos - 9 * SubtitleStyle.current.scale).clamp(0, 100).round()}');
    } catch (_) {} // older libmpv: no secondary-sub-pos, mpv puts the second line at the top
  }

  /// Manual subtitle height, in % of the frame (positive = higher). Shared by every player
  /// in this run, so it survives episode changes.
  static final ValueNotifier<int> subOffset = ValueNotifier(0);

  Future<void> moveSubtitles(int delta) async {
    // xuống: tới đáy màn hình (qua viền đen dưới hình khi "Vừa màn hình"); lên: tới gần đỉnh
    subOffset.value = (subOffset.value + delta).clamp(-60, 80);
    await _applySubtitlePosition();
    _say('Vị trí phụ đề: ${subOffset.value >= 0 ? '+' : ''}${subOffset.value}');
  }

  /// Bilingual mode: second subtitle track (mpv secondary-sid), drawn above the main one.
  final ValueNotifier<String> secondarySubtitle = ValueNotifier('no');

  Future<void> setSecondarySubtitle(String id) async {
    final native = player.platform;
    if (native is! NativePlayer || _disposed) {
      return _say('Phụ đề song ngữ cần trình phát mpv');
    }
    await native.setProperty('secondary-sid', id);
    await native.setProperty('secondary-sub-visibility', 'yes');
    secondarySubtitle.value = id;
    await _applySubtitlePosition();
  }



  /// Chapters of the current file (MKV / MP4 chapter list); 0 or 1 hides the chapter buttons.
  final ValueNotifier<int> chapterCount = ValueNotifier(0);

  Future<void> _readChapters() async {
    final n = int.tryParse(await _prop('chapters')) ?? 0;
    if (!_disposed) chapterCount.value = n;
  }

  Future<void> _mpv(List<String> cmd) async {
    final native = player.platform;
    if (native is NativePlayer && !_disposed) await native.command(cmd);
    if (native is Media3Player && !_disposed) await native.command(cmd);
  }

  /// Previous / next chapter, with its name in the notice.
  Future<void> chapterStep(int delta) async {
    if (chapterCount.value < 2) return;
    final before = int.tryParse(await _prop('chapter')) ?? 0;
    // "back" within the first seconds of a chapter goes to the previous one, like most players
    await _mpv(['add', 'chapter', '$delta']);
    await Future<void>.delayed(const Duration(milliseconds: 150));
    final now = int.tryParse(await _prop('chapter')) ?? before;
    final title = await _prop('chapter-metadata/title');
    _say('Chương ${now + 1}/${chapterCount.value}${title.isNotEmpty ? ': $title' : ''}');
  }

  /// Subtitle timing, ±100 ms per press.
  Future<void> subtitleDelay(double seconds) async {
    if (isMedia3) return _say('Trình phát Media3 chưa chỉnh được lệch phụ đề (đổi sang mpv trong Cài đặt)');
    await _mpv(['add', 'sub-delay', seconds.toStringAsFixed(2)]);
    final d = double.tryParse(await _prop('sub-delay')) ?? 0;
    _say('Lệch phụ đề: ${d >= 0 ? '+' : ''}${(d * 1000).round()} ms');
  }

  Future<void> toggleSubtitles() async {
    await _mpv(['cycle', 'sub-visibility']);
    final on = await _prop('sub-visibility');
    _say(on == 'no' ? 'Đã ẩn phụ đề' : 'Đã hiện phụ đề');
  }

  Future<void> seekRelative(Duration delta) async {
    final duration = player.state.duration;
    var target = player.state.position + delta;
    if (target < Duration.zero) target = Duration.zero;
    if (duration > Duration.zero && target > duration) target = duration;
    await player.seek(target);
  }

  /// Saves the position: straight to the server (`/api/watch/report`, also from the TV) when the page gave a
  /// token, and to the page (its view; old pages store it themselves via `/api/progress`).
  void reportProgress({bool force = false, String? state}) {
    final pos = _lastPosition;
    final dur = _lastDuration;
    if (pos < const Duration(seconds: 5) && !force) return;
    if (pos <= Duration.zero && state != 'ended') return;
    final item = current;
    onProgress(item.key, pos, dur);
    final sync = _sync;
    if (sync != null) {
      final st = state ?? (player.state.playing ? 'playing' : 'paused');
      final addon = item.url.path.startsWith('/x/');
      unawaited(
        sync.report(key: item.key, mid: item.mid, spec: item.spec, pos: pos, dur: dur, state: st, source: addon ? 'addon' : 'torbox'),
      );
    }
  }

  bool _scaled = false;

  /// First file of the request resumed at a position saved on another source of different length: keep the
  /// same point of the film (see [scaleResume]).
  void _scaleResume(Duration d) {
    if (_scaled || index.value != request.index || request.start <= Duration.zero || request.startDur <= Duration.zero) return;
    _scaled = true;
    final target = scaleResume(request.start, request.startDur, d);
    if ((target - request.start).inMilliseconds.abs() > 3000) {
      appLog('resume: source length ${d.inSeconds}s vs ${request.startDur.inSeconds}s -> ${target.inSeconds}s');
      unawaited(player.seek(target));
    }
  }

  bool _frameRateChanged = false;

  /// Frame-rate matching (TV setting): once the film's rate is known, switch the display to a
  /// fitting mode and pause while it settles (the screen may go dark for about a second).
  Future<void> _matchFrameRate() async {
    // Media3 switches the display itself (Media3Host.kt), waiting for the TV like Fladder
    // phones: 120 Hz screens drop to 60 Hz for video on many ROMs; 24 fps on 60 Hz judders (3:2)
    final phone = Platform.isAndroid && !isTvDevice && PlayerSettings.phoneFrameRate;
    if (!(TvPlaybackPrefs.matchFrameRate || phone) || _disposed || isMedia3) return;
    final fps = double.tryParse(await _prop('container-fps')) ?? double.tryParse(await _prop('estimated-vf-fps')) ?? 0;
    if (fps < 10 || fps > 121) return;
    final before = TvPlaybackPrefs.displayRefreshRate();
    final hz = await TvPlaybackPrefs.requestFrameRate(fps);
    appLog(
      'frame rate: film ${fps.toStringAsFixed(3)} fps, display ${before.toStringAsFixed(2)} -> ${hz?.toStringAsFixed(2) ?? 'unchanged'} Hz',
    );
    if (hz == null || _disposed) return;
    _frameRateChanged = true;
    final n = player.platform;
    if (n is NativePlayer) await n.setProperty('display-fps-override', hz.toStringAsFixed(3));
    // phone panels switch refresh rate seamlessly; TVs re-sync HDMI (dark for a moment)
    if (phone || (hz - before).abs() < 0.01) return;
    final wasPlaying = player.state.playing;
    await player.pause();
    await Future<void>.delayed(const Duration(seconds: 2));
    if (wasPlaying && !_disposed) await player.play();
  }

  Future<void> dispose() async {
    if (_disposed) return;
    if (_frameRateChanged) {
      _frameRateChanged = false;
      final hz = await TvPlaybackPrefs.requestFrameRate(0);
      final n = player.platform;
      if (hz != null && n is NativePlayer) await n.setProperty('display-fps-override', hz.toStringAsFixed(3));
    }
    reportProgress(force: true, state: 'stopped');
    _seekReport?.cancel();
    _trTimer?.cancel();
    _syncTimer?.cancel();
    _disposed = true;
    _progressTimer?.cancel();
    _stallTimer?.cancel();
    _noticeTimer?.cancel();
    for (final s in _subs) {
      await s.cancel();
    }
    // Stop only: the libmpv instance is reused by the next session.
    if (isMedia3) {
      await player.dispose();
    } else {
      await player.stop();
      await player.setSubtitleTrack(SubtitleTrack.auto());
    }
    if (_voOverride != null) {
      await _setVoOverride(null);
    }
    PlayerHost.onGpuNextFailed = null;
    await _setLightRender(false);
    if (_hwdecOverride != null) {
      // the libmpv instance is shared: back to the base decoding mode for the next file
      _hwdecOverride = null;
      final n = player.platform;
      if (n is NativePlayer) {
        if (MpvLibrary.iosLegacy) await n.setProperty('videotoolbox-format', 'no');
        await n.setProperty('hwdec', PlayerHost.baseHwdec);
      }
    }
    index.dispose();
    error.dispose();
    recovering.dispose();
    hdrPlan.dispose();
    serverSubtitles.dispose();
    localSubtitles.dispose();
    search.dispose();
    serverSubtitleId.dispose();
    chapterCount.dispose();
    notice.dispose();
  }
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

class SubtitleSearchState {
  const SubtitleSearchState({
    this.key,
    this.loading = false,
    this.results = const [],
    this.note = '',
    this.languages = '',
  });
  final String? key;
  final bool loading;
  final List<ServerSubtitle> results;
  final String note;
  final String languages;

  bool get done => key != null && !loading;
}

/// Subtitle files come in UTF-8 (with or without BOM), UTF-16 or older
/// single-byte encodings; mpv needs UTF-8 text.
String decodeSubtitle(List<int> bytes) {
  if (bytes.length >= 2) {
    final le = bytes[0] == 0xFF && bytes[1] == 0xFE;
    final be = bytes[0] == 0xFE && bytes[1] == 0xFF;
    if (le || be) {
      final units = <int>[];
      for (var i = 2; i + 1 < bytes.length; i += 2) {
        units.add(le ? bytes[i] | (bytes[i + 1] << 8) : (bytes[i] << 8) | bytes[i + 1]);
      }
      return String.fromCharCodes(units);
    }
  }
  var start = 0;
  if (bytes.length >= 3 && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF) start = 3;
  try {
    return utf8.decode(bytes.sublist(start));
  } on FormatException {
    // Not UTF-8: Latin-1 keeps the bytes; old Vietnamese code pages (VNI,
    // TCVN3) need converting to Unicode before use.
    return latin1.decode(bytes.sublist(start));
  }
}

/// What the subtitle sheet shows about a live translation.
class SubtitleTranslationState {
  const SubtitleTranslationState({
    required this.source,
    this.done = 0,
    this.total = 0,
    this.running = false,
    this.error = '',
    this.provider = '',
    this.saved = false,
  });
  final ServerSubtitle source;

  /// The finished translation was saved on the server (in the subtitle list for next time).
  final bool saved;
  final int done;
  final int total;
  final bool running;
  final String error;
  final String provider;
}

/// What the subtitle sheet shows about "Tự khớp thời gian".
class SubtitleSyncState {
  const SubtitleSyncState({
    required this.source,
    required this.state,
    this.step = '',
    this.error = '',
    this.scale = 1,
    this.offset = Duration.zero,
    this.method = '',
    this.note = '',
    this.confident = false,
  });
  final ServerSubtitle source;

  /// running | done | error
  final String state;
  final String step;
  final String error;
  final double scale;
  final Duration offset;
  final String method;
  final String note;
  final bool confident;
}
