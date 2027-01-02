import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart' show LayerVideoController;
// ignore: implementation_imports
import 'package:media_kit_video/src/video_controller/android_video_controller/real.dart' show AndroidVideoController;

import '../../util/log.dart';
import '../media3_player.dart';
import '../mpv_library.dart';
import '../pip.dart';
import '../player_host.dart';
import '../player_settings.dart';
import '../../util/tv_mode.dart';
import '../tv_playback_prefs.dart';
import 'dovi_config.dart';
import 'hdr_pipeline.dart';
import 'hdr_service.dart';
import 'renderer.dart';

/// HDR10 / Dolby Vision of one playback session: decides how the current file is decoded and rendered, first from its
/// container ([prepare]), then from what the player reports ([whenTracksRead], [whenPictureUp]), and sets libmpv
/// accordingly. The per-file settings go away with [restore].
class HdrSession {
  HdrSession(this._host, this.current);

  final PlayerHost _host;

  /// Decision for the file now playing; null until it is open.
  final ValueNotifier<HdrPlan?> current;

  /// Whether the file given to the latest [prepare] is still the one playing.
  bool Function() _alive = () => false;

  /// The file's Dolby Vision record, null when it has none (or it is not known yet).
  DoviConfig? dovi;
  DeviceHdrCaps _caps = const DeviceHdrCaps.unknown();

  /// Per-file hwdec override set by [apply] ('no' | 'mediacodec-copy'); null = base mode.
  String? _hwdecOverride;

  /// iOS: media-kit's libmpv makes VideoToolbox hand 10-bit video over as 8-bit BGRA (OpenGL ES cannot map its
  /// 10-bit buffers), so mpv's renderer never sees the PQ / BT.2020 signal and cannot tone-map: washed-out HDR.
  /// For such a file VideoToolbox decodes to P010 and the frames are copied to mpv ([_iosTenBit]); if that still
  /// comes out as BGRA, ffmpeg decodes it ([_iosSoftware]). Both are per file.
  bool _iosTenBit = false;
  bool _iosSoftware = false;

  /// The decoder in its base mode keeps HDR frames away from mpv's renderer (Android zero-copy, iOS with the old library).
  static bool get _decoderHidesHdr => MpvLibrary.iosLegacy || TvPlaybackPrefs.zeroCopy;
  PlayerEngine get _engine => _host.isMedia3 ? PlayerEngine.media3 : PlayerEngine.mpv;

  /// Android opens the file at once and finds out meanwhile what it is ([begin]); elsewhere that comes first
  /// ([prepare]), where it is known at all.
  bool get decidesWhileOpening => defaultTargetPlatform == TargetPlatform.android;

  void _newFile(String key, bool Function() alive) {
    _alive = alive;
    _tracksKnown = null;
    _iosTenBit = _iosSoftware = _large = _copy = false;
    _key = key;
    _decoderLost = 0;
    PlayerHost.onDecoderLost = _onDecoderLost;
  }

  /// Reads the container before the player opens it. Null when another file took over meanwhile.
  Future<HdrPlan?> prepare({required String key, required Uri url, required bool Function() alive}) async {
    _newFile(key, alive);
    await MpvLibrary.opening();
    final found = await HdrService.preflight(
      key: key,
      url: url,
      engine: _engine,
      zeroCopy: _decoderHidesHdr,
      gpuNext: PlayerHost.gpuNextAvailable,
      metal: MpvLibrary.next,
    );
    if (!alive()) return null;
    dovi = found.dovi;
    _caps = found.caps;
    return current.value = found.plan;
  }

  /// The player is about to open the file: its header is read beside it, over a connection of its own. mpv waits
  /// before it chooses a decoder ([tracksKnown]), ExoPlayer only for the Dolby Vision streams where it matters
  /// (DvPolicy.hint). [refused]: the film cannot be shown here in its colours.
  void begin({
    required String key,
    required Uri url,
    required bool Function() alive,
    required void Function(HdrPlan plan) refused,
  }) {
    _newFile(key, alive);
    dovi = null;
    final header = _readHeader(key, url, alive);
    void tell(HdrPlan? plan) {
      if (plan != null && plan.blocked && alive()) refused(plan);
    }

    _tracksKnown = () async => tell(await _decide(header));
    final p = _host.player.platform;
    if (p is Media3Player) {
      header.then((_) async {
        if (!alive()) return;
        final plan = current.value = _planWith(_signalInHeader);
        if (!plan.blocked) await p.header(dolbyVision: dovi?.toMap(), fps: HdrService.frameRate(key));
        tell(plan);
      }).ignore();
    }
  }

  Future<void> Function()? _tracksKnown;

  /// From mpv's hook before the first decoder is opened; mpv waits for it.
  Future<void> tracksKnown() async => _tracksKnown?.call();

  Future<void> _readHeader(String key, Uri url, bool Function() alive) async {
    final caps = await HdrService.caps();
    if (alive()) _caps = caps;
    final found = caps.known ? await HdrService.probe(key, url) : null;
    if (found == null || !alive()) return;
    dovi = found;
    appLog('hdr: ${found.label} level ${found.level} compat ${found.blCompat}');
  }

  VideoSignal? get _signalInHeader => switch (HdrService.video(_key)?.transfer) {
    null => null,
    16 => const VideoSignal(transfer: Transfer.pq),
    18 => const VideoSignal(transfer: Transfer.hlg),
    _ => const VideoSignal(transfer: Transfer.sdr),
  };

  /// Only these carry HDR; the others need not wait for the header.
  static const _hdrCodecs = {'hevc', 'av1', 'vp9', 'vvc'};

  /// How long mpv waits for the header once it has read it itself: both started together.
  static const _headerLate = Duration(milliseconds: 1200);

  /// mpv knows the tracks of the file and is about to open a decoder. Null when another file took over.
  Future<HdrPlan?> _decide(Future<void> header) async {
    final alive = _alive;
    if (!alive()) return null;
    final (codec, found) = await _pictureTrack();
    final straight = Platform.isAndroid && !isTvDevice && TvPlaybackPrefs.zeroCopy;
    if (straight || found != null || _hdrCodecs.contains(codec)) {
      await header.timeout(_headerLate, onTimeout: () => appLog('hdr: đầu file chưa đọc xong, mở phim trước'));
    }
    final caps = await HdrService.caps();
    if (!alive()) return null;
    _caps = caps;
    dovi ??= found;
    if (straight) {
      final video = HdrService.video(_key);
      _copy = !(video?.plainSdr ?? false) || dovi != null || _wrongColours.contains(_key);
      appLog('hdr: ${video ?? 'không đọc được mô tả hình'} → ${_copy ? 'chép khung hình' : 'hình đi thẳng ra GPU'}');
    }
    final plan = current.value = _planWith(_signalInHeader);
    if (!plan.blocked) await apply(plan);
    return plan;
  }

  /// Codec and Dolby Vision record of the picture, before any track is chosen.
  Future<(String, DoviConfig?)> _pictureTrack() async {
    final count = int.tryParse(await _host.prop('track-list/count')) ?? 0;
    for (var i = 0; i < count; i++) {
      final [type, still, codec, profile, level] = await _host.props([
        for (final n in const ['type', 'albumart', 'codec', 'dolby-vision-profile', 'dolby-vision-level']) 'track-list/$i/$n',
      ]);
      if (type != 'video' || still == 'yes') continue;
      final p = int.tryParse(profile) ?? 0;
      return (codec, p > 0 ? DoviConfig(profile: p, level: int.tryParse(level) ?? 0) : null);
    }
    return ('', null);
  }

  /// Dolby Vision record as mpv's demuxer reports it for the current track, null when it has none.
  Future<DoviConfig?> _mpvDovi() async {
    final profile = int.tryParse(await _host.prop('current-tracks/video/dolby-vision-profile'));
    if (profile == null || profile <= 0) return null;
    return DoviConfig(
      profile: profile,
      level: int.tryParse(await _host.prop('current-tracks/video/dolby-vision-level')) ?? 0,
    );
  }

  HdrPlan _planWith([VideoSignal? signal]) => planHdr(
    engine: _engine,
    device: _caps,
    dovi: dovi,
    signal: signal,
    zeroCopy: _decoderHidesHdr,
    gpuNext: PlayerHost.gpuNextAvailable,
    metal: MpvLibrary.next,
  );

  String? _voOverride;

  /// gpu-next for this file: Dolby Vision profile 5 always (only libplacebo shows it right); HDR10 / HLG (and Dolby
  /// Vision played as its HDR base layer) when the setting is "Tự động", for libplacebo's tone mapping. SDR files keep
  /// the legacy renderer. Not when gpu-next already failed to start on this device.
  bool _needsGpuNext(HdrPlan plan) {
    // iOS shows everything else itself, HDR10 / HLG included
    if (MpvLibrary.direct) return plan.pipeline == Pipeline.dolbyVisionConvert || _coloured;
    if (!Platform.isAndroid || !PlayerHost.gpuNextAvailable) return false;
    if (plan.forceSoftwareDecode) return true;
    final hdr = plan.baseLayer == BaseLayer.hdr10 || plan.baseLayer == BaseLayer.hlg;
    return hdr && PlayerSettings.renderer == VideoRenderer.auto;
  }

  bool _coloured = false;

  /// iOS: brightness, contrast and saturation are the work of mpv's renderer. Such a film is drawn by it, without the
  /// small window (Picture in Picture).
  Future<void> colours(bool on) async {
    if (!MpvLibrary.direct || on == _coloured) return;
    _coloured = on;
    final plan = current.value;
    if (plan != null) await apply(plan);
  }

  /// Render options changed for the current file, with the values they had before (restored afterwards).
  final Map<String, String> _renderSaved = {};

  /// 4K on a phone or tablet: the decoder keeps up but presenting does not (display drops). Light rendering for that
  /// file, as mpv's `fast` profile: plain bilinear scaling of the 4K picture instead of linear-light / anti-aliased
  /// passes. Dolby Vision through gpu-next also goes without per-frame peak detection (its RPU already carries the
  /// scene brightness). Colour handling (reshaping, tone and gamut mapping) is unchanged.
  static const _lightRender = {
    'dscale': 'bilinear',
    'correct-downscaling': 'no',
    'linear-downscaling': 'no',
    'sigmoid-upscaling': 'no',
    'cscale': 'bilinear',
  };
  static const _noPeakDetection = {'hdr-compute-peak': 'no', 'allow-delayed-peak-detect': 'yes'};

  /// A picture of about 4K on Android, known once it is up.
  bool _large = false;
  Set<String> _renderKeys = const {};

  /// Phones and tablets: this film is copied through memory, because its header does not prove that the decoder may
  /// draw it straight ([VideoConfig.plainSdr]). Decided before the film is opened and never changed while it plays:
  /// some devices hang when a decoder that drew straight is replaced by one that copies.
  bool _copy = false;

  /// Films whose colours turned out to be guessed by Android although the header looked fine: copied the next time.
  static final Set<String> _wrongColours = {};
  String _key = '';

  static bool isLarge(int width, int height) => width * height >= 3200 * 1300;

  Future<void> _setLightRender(Map<String, String> want) async {
    final n = _host.player.platform;
    if (n is! NativePlayer || setEquals(want.keys.toSet(), _renderKeys)) return;
    _renderKeys = want.keys.toSet();
    if (_renderSaved.isNotEmpty) {
      final back = Map.of(_renderSaved);
      _renderSaved.clear();
      await n.setProperties(back);
    }
    if (want.isEmpty) return;
    final names = want.keys.toList();
    final now = await _host.props(names);
    for (final (i, name) in names.indexed) {
      // empty is a value of its own for cscale ("as scale"), for the others it means: not known
      if (now[i].isNotEmpty || name == 'cscale') _renderSaved[name] = now[i];
    }
    await n.setProperties({for (final k in _renderSaved.keys) k: want[k]!});
    appLog('player: kết xuất nhẹ cho file này (${_renderSaved.keys.join(', ')})');
  }

  /// Per-file video output (media_kit keeps it across surface re-creation); null = the app's renderer.
  Future<void> _setVoOverride(String? vo) async {
    if (vo == _voOverride) return;
    final c = await _host.video?.platform.future;
    if (c is LayerVideoController) {
      await c.setVoOverride(vo);
      _voOverride = vo;
      unawaited(Pip.refresh());
      appLog('player: vo=${c.vo} cho file này');
      return;
    }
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

  Future<void> _setDecoder(NativePlayer n, String? hwdec) async {
    // read when the decoder is (re)created, so before hwdec
    if (MpvLibrary.iosLegacy) await n.setProperty('videotoolbox-format', hwdec == 'videotoolbox-copy' ? 'p010' : 'no');
    await n.setProperty('hwdec', hwdec ?? PlayerHost.baseHwdec);
    _hwdecOverride = hwdec;
  }

  void _onDecoderLost() => unawaited(decoderLost());
  int _decoderLost = 0;
  bool _rescuing = false;

  /// Android took the hardware decoder away (another app, low memory): mpv then decodes the rest of the film with the
  /// CPU. Asks for the hardware again, at most twice a film.
  Future<void> decoderLost() async {
    final n = _host.player.platform;
    if (_rescuing || _decoderLost >= 2 || n is! NativePlayer) return;
    _rescuing = true;
    final alive = _alive;
    try {
      await Future<void>.delayed(const Duration(seconds: 2));
      if (!alive() || _closed || _hwdecOverride == 'no') return;
      if (await _host.prop('hwdec-current') != 'no') return;
      _decoderLost++;
      appLog('player: hệ thống thu hồi bộ giải mã, đang giải mã mềm → xin lại phần cứng (lần $_decoderLost)');
      await _serial(() async {
        if (_closed || !alive()) return;
        // the same value again would change nothing
        await n.setProperty('hwdec', 'no');
        await _setDecoder(n, _hwdecOverride);
      });
    } finally {
      _rescuing = false;
    }
  }

  bool _closed = false;
  Future<void> _last = Future.value();

  /// One change of renderer / decoder at a time: closing the player while a film is being set up must come after it.
  Future<void> _serial(Future<void> Function() change) => _last = _last.then((_) => change()).catchError((Object e) {
    appLog('hdr: $e');
  });

  /// The libmpv instance is shared: back to the app's renderer and decoding mode for the next session.
  Future<void> restore() {
    _closed = true;
    unawaited(MpvLibrary.closed());
    return _serial(_restore);
  }

  Future<void> _restore() async {
    await _setVoOverride(null);
    PlayerHost.onGpuNextFailed = null;
    if (PlayerHost.onDecoderLost == _onDecoderLost) PlayerHost.onDecoderLost = null;
    _tracksKnown = null;
    await _setLightRender(const {});
    _large = _copy = false;
    final n = _host.player.platform;
    if (_hwdecOverride != null && n is NativePlayer) await _setDecoder(n, null);
  }

  /// mpv with zero-copy MediaCodec cannot tone-map (the renderer never sees the PQ frames, so HDR looks
  /// washed out): copy mode for HDR files. [HdrPlan.forceCopyDecode] says when.
  Future<void> apply(HdrPlan plan) => _serial(() => _apply(plan));

  Future<void> _apply(HdrPlan plan) async {
    final n = _host.player.platform;
    if (n is! NativePlayer || _closed) return;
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
          : ((plan.forceCopyDecode || _copy) && TvPlaybackPrefs.zeroCopy)
          ? 'mediacodec-copy'
          : null;
    }
    // Dolby Vision profile 5 is reshaped by libplacebo: gpu-next for this file when the app runs the legacy renderer.
    // Decided from what the app *asked* libmpv for (the setting), not from the last verified vo: a previous file's
    // per-file gpu-next must not make the next one skip it.
    final vo = _needsGpuNext(plan) && PlayerHost.renderer.requested != 'gpu-next' ? 'gpu-next' : null;
    final changed = want != _hwdecOverride;
    // Leaving zero-copy: the decoder writes into textures of the output, so it goes first.
    if (changed && want != null) await _setDecoder(n, want);
    await _setVoOverride(vo);
    if (changed && want == null) await _setDecoder(n, null);
    final convert = plan.pipeline == Pipeline.dolbyVisionConvert;
    await _setLightRender({if (convert || _large) ..._lightRender, if (convert) ..._noPeakDetection});
    if (changed && want != null) {
      final why = MpvLibrary.iosLegacy
          ? (want == 'no' ? 'VideoToolbox không trả P010' : 'VideoToolbox trả P010 để mpv ánh xạ tông')
          : want == 'no'
          ? 'gpu-next cần RPU từ ffmpeg'
          : _copy
          ? 'xem dòng mô tả hình ở trên'
          : 'zero-copy không ánh xạ tông được';
      appLog('hdr: hwdec=$want cho ${plan.source} ($why)');
    }
  }

  /// iOS, once the first picture is up: VideoToolbox frames that arrive as BGRA are a 10-bit stream whose colour
  /// signal is hidden from mpv (see [_iosTenBit]). Restarts the decoder one step further (P010 copy, then software)
  /// and plans again with the real signal. True when it took over [whenPictureUp].
  Future<bool> _iosUnhideTenBit() async {
    if (!MpvLibrary.iosLegacy || _host.isMedia3 || _iosSoftware) return false;
    Future<bool> hidden() async {
      if (!(await _host.prop('hwdec-current')).startsWith('videotoolbox')) return false;
      return (await _host.props(['video-params/pixelformat', 'video-params/hw-pixelformat'])).any((f) => f.startsWith('bgr'));
    }

    if (!await hidden()) return false;
    final alive = _alive;
    if (_iosTenBit || _hwdecOverride == 'videotoolbox-copy') {
      _iosSoftware = true;
    } else {
      _iosTenBit = true;
    }
    appLog('hdr: iOS: video 10-bit đang ra BGRA 8-bit → ${_iosSoftware ? 'giải mã mềm' : 'VideoToolbox P010'}');
    await apply(current.value ?? const HdrPlan(pipeline: Pipeline.standard, source: 'SDR', output: 'SDR'));
    // the decoder restarts at the current position (may refetch over the network): wait for its first frame
    for (var i = 0; i < 100; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
      if (!alive()) return true;
      // a real software format: not the old frames (`videotoolbox` / `bgr*`), not the gap while the decoder restarts
      final fmt = await _host.prop('video-params/pixelformat');
      if (fmt.isNotEmpty && fmt != 'videotoolbox' && !fmt.startsWith('bgr')) break;
    }
    await whenPictureUp();
    return true;
  }

  /// The container probe before opening missed (slow first byte): as soon as mpv has read the tracks, before the first
  /// frame is decoded, look at the Dolby Vision profile it reports and switch decoder / renderer then, instead of
  /// after the first picture (green flash, decoder restarted mid-GOP).
  Future<void> whenTracksRead() async {
    if (_host.isMedia3 || dovi != null || !HdrService.enabled || decidesWhileOpening) return;
    final alive = _alive;
    for (var i = 0; i < 300; i++) {
      if (!alive() || dovi != null) return;
      if ((await _host.prop('current-tracks/video/id')).isNotEmpty) {
        final found = await _mpvDovi();
        if (found == null || !alive()) return;
        dovi = found;
        final plan = _planWith();
        appLog('hdr: mpv báo Dolby Vision P${found.profile} ngay khi mở track → $plan');
        current.value = plan;
        if (plan.forceSoftwareDecode || plan.forceCopyDecode) await apply(plan);
        return;
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
  }

  /// Once the picture is up the decoder reports the colour signal: plain HDR10 / HLG (no Dolby Vision
  /// record) is only known now. Re-plans with it and logs the result.
  Future<void> whenPictureUp() async {
    final alive = _alive;
    if (!HdrService.enabled || !alive()) return;
    // "Playing" can come before the first decoded frame, and mpv knows the colour signal only with that frame: read
    // too early, an HDR10 file looks like SDR and keeps the SDR path.
    for (var i = 0; !_host.isMedia3 && i < 100 && (await _host.prop('video-params/gamma')).isEmpty; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
      if (!alive()) return;
    }
    unawaited(MpvLibrary.worked());
    if (await _iosUnhideTenBit()) return;
    final p = _host.player.platform;
    final Transfer transfer;
    String? primaries;
    if (p is Media3Player) {
      final input = p.hdr['input'];
      transfer = transferFromMpv(input is Map ? input['transfer'] as String? : null);
      primaries = input is Map ? input['primaries'] as String? : null;
    } else {
      final [gamma, prim] = await _host.props(['video-params/gamma', 'video-params/primaries']);
      transfer = transferFromMpv(gamma);
      primaries = prim;
      if (dovi == null) {
        // The container probe before opening can time out (slow first byte, no Range): mpv's demuxer reports the
        // Dolby Vision profile of the track itself, so a P5 file is still recognised and switched to the
        // reshaping path instead of staying green / purple.
        dovi = await _mpvDovi();
        if (dovi != null) appLog('hdr: mpv báo Dolby Vision P${dovi!.profile} (probe trước khi mở không đọc được)');
      }
    }
    if (Platform.isAndroid && !isTvDevice) {
      final s = _host.player.state;
      _large = isLarge(s.width ?? 0, s.height ?? 0);
      if (TvPlaybackPrefs.zeroCopy && !_copy && primaries == 'bt.2020' && _wrongColours.add(_key)) {
        appLog('hdr: Android coi phim là BT.2020 dù đầu file không nói vậy: lần mở sau sẽ chép khung hình');
      }
    }
    final plan = _planWith(VideoSignal(transfer: transfer, primaries: primaries));
    if (!alive()) return;
    await _verifyRenderer();
    if (!alive()) return;
    current.value = plan;
    appLog('hdr: $plan');
    // Idempotent: only changes what differs (plain HDR10 is only known now, so its gpu-next switch happens here).
    if (!_host.isMedia3) await apply(plan);
  }

  /// Reads what libmpv is really rendering with (never trusts the request) and logs it once per change.
  Future<void> _verifyRenderer() async {
    final p = _host.player.platform;
    if (p is! NativePlayer || !PlayerHost.rendererManaged) return;
    String active;
    String note = '';
    // A per-file vo (Dolby Vision P5) is not the app's renderer: do not record it as the verified one.
    if (_voOverride != null) return;
    if (PlayerHost.ownsVo) {
      active = await _host.prop('current-vo'); // mpv reports the selected vo for the --vo path
      if (active.isEmpty || active == 'null') return; // 'null': the surface is just being replaced
    } else {
      [active, note] = await _host.props(['user-data/torbox/renderer', 'user-data/torbox/renderer-note']);
      if (active.isEmpty) return;
    }
    final prev = PlayerHost.renderer;
    final next = prev.verified(active, note);
    if (prev.active != next.active) appLog('player: $next');
    PlayerHost.renderer = next;
  }

  /// Rows for the diagnostics overlay: the signal, the Dolby Vision record, the display, the decision.
  Future<List<(String, String)>> rows() async {
    final plan = current.value;
    if (plan == null) return const [];
    final p = _host.player.platform;
    final [peak, primaries, matrix, gamma, levels, format, tone, trc, peakMode, vo, hwdec, version] = await _host.props([
      'video-params/sig-peak', 'video-params/primaries', 'video-params/colormatrix', 'video-params/gamma', //
      'video-params/colorlevels', 'video-params/pixelformat', 'tone-mapping', 'target-trc', 'hdr-compute-peak', //
      'current-vo', 'hwdec-current', 'mpv-version', //
    ]);
    final String signal;
    if (p is Media3Player) {
      final i = p.hdr['input'];
      final m = i is Map ? i : const {};
      String v(String k) => m[k] == null ? '?' : '${m[k]}';
      signal =
          'màu ${v('primaries')} · truyền ${v('transfer')} · ${v('range')} · ${v('bitDepth')} bit'
          '${m['maxCll'] != null ? ' · MaxCLL ${m['maxCll']} MaxFALL ${m['maxFall']}' : ''}';
    } else {
      signal =
          'màu $primaries · ma trận $matrix · truyền $gamma · $levels · $format${peak.isNotEmpty ? ' · đỉnh $peak' : ''}';
    }
    final d = dovi;
    final c = _caps;
    final dvNote = p is Media3Player ? '${p.hdr['dvNote'] ?? ''}' : '';
    return [
      if (PlayerHost.rendererManaged)
        ('Bộ kết xuất', '${PlayerHost.renderer} · cài đặt ${PlayerSettings.renderer.label}'
            ' · vo $vo · mpv $version'),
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
      ('Ánh xạ tông', p is Media3Player ? 'hệ thống (compositor/màn hình)' : '$tone · target-trc $trc · peak $peakMode'),
      if (p is! Media3Player)
        (
          'Bộ kết xuất',
          'vo $vo · hwdec $hwdec · ma trận $matrix',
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
}
