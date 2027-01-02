import 'dart:io' show Platform;
import 'dart:async';
import 'dart:math' show max;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart' show kDoubleTapSlop, kDoubleTapTimeout;
import 'package:flutter/services.dart';
import 'package:iconsax_plus/iconsax_plus.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:window_manager/window_manager.dart';

import '../bridge.dart';
import '../util/device_controls.dart';
import '../util/format.dart';
import '../util/fullscreen.dart';
import '../util/log.dart';
import '../util/tv_mode.dart';
import '../cast/dlna/session.dart';
import '../cast/dlna_ui.dart';
import '../cast/dlna/compat.dart';
import '../cast/dlna/device.dart';
import 'alt_confirm.dart';
import '../theme.dart';
import 'hdr/hdr_pipeline.dart';
import 'media3_player.dart';
import 'picture_zoom.dart';
import 'media_controls.dart';
import 'pip.dart';
import 'tv_playback_prefs.dart';
import 'player_settings.dart';
import 'player_settings_screen.dart';
import 'page_link.dart';
import 'playback_controller.dart';
import 'player_host.dart';
import 'widgets/debug_overlay.dart';
import 'widgets/live.dart';
import 'picture_session.dart';
import 'skip_session.dart';
import 'watch_guard.dart';
import 'widgets/more_sheet.dart';
import 'widgets/progress_bar.dart';
import 'widgets/touch_layer.dart';
import 'widgets/watch_overlays.dart';
import 'widgets/subtitle_style_sheet.dart';
import 'widgets/track_sheets.dart';

/// How a player opens over the current screen. It comes back with a session when the film went on to a DLNA TV: the
/// remote for it ([DlnaRemoteScreen]) takes the player's place, over whatever the player was opened from.
Route<DlnaSession> playerRoute(Widget Function() player) => PageRouteBuilder<DlnaSession>(
  opaque: true,
  transitionDuration: const Duration(milliseconds: 220),
  pageBuilder: (_, _, _) => player(),
  transitionsBuilder: (_, anim, _, child) => FadeTransition(opacity: anim, child: child),
);

/// Lets something outside the screen (the TV receiver) drive the open player.
class PlayerRemote {
  PlaybackController? controller;
  Future<void> Function()? close;
}

/// Full-screen player. Layout and interactions follow Fladder's DesktopControls:
/// gradient top bar with the title, a bottom panel with progress, info chips,
/// track buttons and a large tonal play button; mouse hover reveals controls,
/// touch uses tap / double-tap-to-seek.
class PlayerScreen extends StatefulWidget {
  const PlayerScreen({
    super.key,
    required this.request,
    required this.onProgress,
    required this.onClosed,
    this.page,
    this.remote,
  });

  final PageLink? page;
  final PlayerRemote? remote;

  final PlayRequest request;
  final ProgressCallback onProgress;
  final ValueChanged<String> onClosed;

  /// Closes the player on screen, whoever opened it: there is only one film at a time.
  static Future<void> closeOpen() async {
    for (final p in _PlayerScreenState._open.reversed.toList()) {
      await p._close();
    }
  }

  @override
  State<PlayerScreen> createState() => _PlayerScreenState();
}

class _PlayerScreenState extends State<PlayerScreen> {
  late final PlaybackController c = PlaybackController(
    request: widget.request,
    onProgress: widget.onProgress,
    page: widget.page,
  );
  late final Future<void> _ready = c.init();
  final FocusNode _focus = FocusNode();
  final FocusNode _playFocus = FocusNode(debugLabel: 'play');

  static final List<_PlayerScreenState> _open = [];

  /// The controls are shown. Showing or hiding them rebuilds what changes with it, not the whole screen.
  final ValueNotifier<bool> _shown = ValueNotifier(true);
  bool get _overlay => _shown.value;
  Timer? _hideTimer;
  bool _closing = false;

  /// Desktop: the video texture is taken out of the tree while the window
  /// changes size (fullscreen on/off, closing). Resizing the Windows window
  /// while libmpv keeps drawing into the texture froze the whole app
  /// ("Not Responding", last frame stuck, stream still downloading).
  bool _videoVisible = true;
  bool _resizing = false;
  final ValueNotifier<({bool forward, int seconds})?> _seekFlash = ValueNotifier(null);
  Timer? _seekFlashTimer;
  double? _volumeBeforeMute;

  /// Picture mode, kept for the next sessions (like most players).
  static VideoFit _fitMode = VideoFit.contain;
  VideoFit get _fit => _fitMode;
  set _fit(VideoFit v) {
    setState(() => _fitMode = v);
    _applyFit();
  }

  /// Media3 (TV): the picture is a native view under Flutter, its resize mode follows [_fit].
  /// Forced aspect ratios are not available there and fall back to "fit".
  void _applyFit() {
    final p = c.player.platform;
    _zoom = PictureZoom.none;
    if (p is! Media3Player) return;
    p.setFit(switch (_fitMode) {
      VideoFit.cover => 'zoom',
      VideoFit.fill => 'fill',
      _ => 'fit',
    });
  }

  /// Media3 on a TV: transparent player screen, the video is under the Flutter surface.
  final bool _media3 = TvPlaybackPrefs.nativePlayer;

  /// Two fingers on the picture: zoomed on top of "Vừa màn hình" / "Tự do" (mpv does it, see [PictureZoom]).
  PictureZoom _zoom = PictureZoom.none;
  PictureZoom? _pinchFrom;
  double _pinchScale = 1;
  bool _pinching = false;


  // One-finger vertical swipes (touch): left half = brightness, right half = volume.
  String? _swipeSide;
  double _swipeValue = 0;
  bool _swipeIsPinch = false;
  final ValueNotifier<({bool brightness, double value})?> _level = ValueNotifier(null);
  Timer? _levelTimer;
  bool _brightnessChanged = false;

  bool get _touch => !isDesktop;

  @override
  void initState() {
    super.initState();
    _open.add(this);
    FullscreenHelper.enterPlayer();
    _restartHideTimer();
    widget.remote
      ?..controller = c
      ..close = _close;
    // Resumed from elsewhere (TV remote, phone): let the controls fade again.
    _ready.then((_) {
      if (!mounted) return;
      _applyFit();
      _startGuard();
      unawaited(_restoreLevels());
      Pip.follow(c.player);
      _playingSub = c.player.stream.playing.listen((playing) {
        if (playing && _overlay) _restartHideTimer();
        if (playing) _guardAnswered(); // started again, here or from the phone
        _armPip(playing);
      });
      // the window takes the film's shape, known only once the file is open
      _shapeSub = c.player.stream.height.listen((h) {
        if (h != null) _armPip(c.player.state.playing);
      });
      if (c.player.state.playing) _armPip(true); // started before anyone listened
      Pip.onDismissed = () {
        if (mounted) c.player.pause();
      };
      Pip.onScreenOff = () {
        if (mounted) c.player.pause();
      };
      Pip.onSkip = c.seekRelative;
      if (Platform.isIOS) _lifecycle = AppLifecycleListener(onStateChange: _onIosLifecycle);
      Pip.active.addListener(_onPip);
      if (MediaControls.needed && !c.isMedia3) _controls = MediaControls(c, onPlay: _onOutsidePlay);
      c.opening.addListener(_warmUp);
      windowMinimised.addListener(_onMinimised);
    }, onError: (_) {});
  }

  Timer? _unseen;

  /// Nobody sees the picture of a minimised window, yet it is decoded and drawn: after a moment mpv lets go of it and the
  /// sound goes on alone. The picture is back with the window.
  void _onMinimised() {
    _unseen?.cancel();
    if (!windowMinimised.value) return unawaited(c.soundOnly(false));
    _unseen = Timer(const Duration(seconds: 5), () {
      final now = c.player.state;
      if (now.playing && now.track.audio.id != 'no') unawaited(c.soundOnly(true));
    });
  }

  /// The film is on: what the first sheet will need is made ready meanwhile.
  void _warmUp() {
    if (!mounted || c.opening.value) return;
    c.opening.removeListener(_warmUp);
    unawaited(warmUpText(Theme.of(context).textTheme));
  }

  /// Phones: Home while playing shrinks the film into a small window.
  void _armPip(bool playing) {
    final w = c.player.state.width ?? 16, h = c.player.state.height ?? 9;
    Pip.arm(playing && PlayerSettings.autoPip, width: w, height: h);
  }

  SkipSession? _skip;
  PictureSession? _picture;
  final _guard = WatchGuard.instance;
  bool _locked = false;

  /// Speed before a finger was held down ([TouchLayer.onHold]).
  double? _rateBeforeHold;

  Future<void> _guardPause() => c.player.pause();

  /// Another episode is on, chosen here or on the phone: nothing left to ask.
  void _guardAnswered() => _guard.stopped.value = null;

  void _startGuard() {
    setState(() {
      _skip = SkipSession(c);
      if (!c.isMedia3) _picture = PictureSession(c);
    });
    _guard.attach(pause: _guardPause, say: c.say);
    c.index.addListener(_guardAnswered);
    c.error.addListener(_unlockOnError);
    c.altConfirm.addListener(_askUncached);
  }

  void _stopGuard() {
    _skip?.dispose();
    _picture?.dispose();
    _guard.detach(_guardPause);
    if (_skip == null) return;
    c.index.removeListener(_guardAnswered);
    c.error.removeListener(_unlockOnError);
    c.altConfirm.removeListener(_askUncached);
  }

  void _unlockOnError() {
    if (mounted && _locked && c.error.value != null) setState(() => _locked = false);
  }

  void _resumeFromGuard(GuardStop stop) {
    _guard.resume();
    if (stop == GuardStop.sleepTimer || !c.hasNext) {
      c.player.play();
    } else {
      c.next();
    }
  }

  MediaControls? _controls;

  /// ▶ on the lock screen, the notification or the headphones.
  void _onOutsidePlay() {
    _guard.touch();
    if (_guard.stopped.value case final stop?) return _resumeFromGuard(stop);
    if (c.error.value != null) {
      unawaited(c.retry());
    } else {
      unawaited(c.player.play());
    }
  }

  void _lock() {
    setState(() => _locked = true);
    _setOverlay(false);
  }

  Future<void> _onHold(bool on) async {
    if (on) {
      _rateBeforeHold = c.player.state.rate;
      await c.player.setRate(TouchLayer.holdRate);
    } else if (_rateBeforeHold != null) {
      final back = _rateBeforeHold!;
      await c.player.setRate(back);
      _rateBeforeHold = null;
    }
  }

  AppLifecycleListener? _lifecycle;

  /// iOS: leaving the app pauses the film (as [Video] does elsewhere), unless it goes on in the small window. iOS
  /// opens that window while the app leaves; a moment later it is known for sure.
  Future<void> _onIosLifecycle(AppLifecycleState state) async {
    if (state != AppLifecycleState.paused && state != AppLifecycleState.detached) return;
    if (!c.player.state.playing || Pip.active.value) return;
    if (Pip.available && PlayerSettings.autoPip) {
      await Future<void>.delayed(const Duration(milliseconds: 500));
      if (!mounted || Pip.active.value || WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) return;
    }
    await c.player.pause();
  }

  StreamSubscription<bool>? _playingSub;
  StreamSubscription<int?>? _shapeSub;
  StreamSubscription<double>? _volumeSub, _rateSub;
  Timer? _saveLevels;

  /// Độ sáng / âm lượng / tốc độ của lần trước (Cài đặt trình phát → Ghi nhớ), rồi theo dõi để nhớ thay đổi mới.
  Future<void> _restoreLevels() async {
    final p = c.player;
    if (PlayerSettings.rememberVolume && PlayerSettings.lastVolume != null) {
      await p.setVolume(PlayerSettings.lastVolume!.clamp(0, 100));
    }
    if (PlayerSettings.rememberRate && PlayerSettings.lastRate != null && PlayerSettings.lastRate != 1) {
      await p.setRate(PlayerSettings.lastRate!.clamp(0.25, 4));
    }
    if (_touch && !isTvDevice && PlayerSettings.rememberBrightness && PlayerSettings.lastBrightness != null) {
      try {
        await DeviceControls.setBrightness(PlayerSettings.lastBrightness);
        _brightnessChanged = true;
      } on Object {
        // máy không cho chỉnh
      }
    }
    if (!mounted) return;
    void later() {
      _saveLevels?.cancel();
      _saveLevels = Timer(const Duration(seconds: 1), () => unawaited(PlayerSettings.saveLast()));
    }

    _volumeSub = p.stream.volume.listen((v) {
      if (!PlayerSettings.rememberVolume) return;
      PlayerSettings.lastVolume = v;
      later();
    });
    _rateSub = p.stream.rate.listen((r) {
      if (!PlayerSettings.rememberRate || _rateBeforeHold != null) return;
      PlayerSettings.lastRate = r;
      later();
    });
  }

  bool _left = false;

  /// Hands back everything the next player may want. Done when leaving, not when this screen is gone: its closing
  /// animation takes a moment, and what this player still did then would hit the next one.
  void _leave() {
    if (_left) return;
    _left = true;
    final remote = widget.remote;
    if (remote?.controller == c) {
      remote!
        ..controller = null
        ..close = null;
    }
    _stopGuard();
    _hideTimer?.cancel();
    _seekFlashTimer?.cancel();
    _levelTimer?.cancel();
    _pressTimer?.cancel();
    for (final s in [_playingSub, _shapeSub, _volumeSub, _rateSub]) {
      s?.cancel();
    }
    if (_saveLevels?.isActive ?? false) {
      _saveLevels!.cancel();
      unawaited(PlayerSettings.saveLast());
    }
    Pip.active.removeListener(_onPip);
    windowMinimised.removeListener(_onMinimised);
    _unseen?.cancel();
    _lifecycle?.dispose();
    unawaited(Pip.release());
    _controls?.close();
    // Brightness was only changed for this screen: hand it back to the system.
    if (_brightnessChanged) DeviceControls.setBrightness(null).catchError((_) {});
    // Final progress is reported inside c.dispose(); then tell the page.
    final key = c.current.key, onClosed = widget.onClosed;
    unawaited(c.dispose().whenComplete(() => onClosed(key)));
  }

  @override
  void dispose() {
    _open.remove(this);
    _leave();
    if (!_closing) FullscreenHelper.exitPlayer();
    _playFocus.dispose();
    _focus.dispose();
    _level.dispose();
    _seekFlash.dispose();
    _shown.dispose();
    super.dispose();
  }

  void _restartHideTimer() {
    _hideTimer?.cancel();
    _hideTimer = Timer(const Duration(seconds: 4), () {
      if (!mounted || !c.initialized) return;
      if (c.player.state.playing) _setOverlay(false);
    });
  }

  void _showOverlay([bool show = true]) {
    if (_locked && show) return; // keys of a headset or keyboard still work, without bringing the buttons back
    if (_overlay != show) _setOverlay(show);
    if (show) _restartHideTimer();
  }

  void _setOverlay(bool show) {
    _shown.value = show;
    // TV: hidden controls must not keep the D-pad focus
    if (!show && isTvDevice && _focus.canRequestFocus) _focus.requestFocus();
    if (c.initialized) c.raiseSubtitles(show);
  }

  /// Leaves the player, with whatever is open over it (a sheet, a dialog). [cast]: the film goes on on that TV.
  Future<void> _close([DlnaSession? cast]) async {
    if (_closing) return;
    _closing = true;
    appLog('player: close (fullscreen ${FullscreenHelper.isFullscreen.value})');
    if (isDesktop) {
      await _dropVideo();
      try {
        await c.player.pause().timeout(const Duration(seconds: 2));
      } catch (_) {}
      // Windows web window mode: the app window goes away anyway, so hide it
      // first; leaving fullscreen then happens on a hidden window.
      if (FullscreenHelper.escapeClosesPlayer && cast == null) {
        try {
          await windowManager.hide();
        } catch (e) {
          appLog('player: hide window: $e');
        }
      }
    }
    await FullscreenHelper.exitPlayer();
    if (!mounted) return;
    _leave();
    final route = ModalRoute.of(context);
    if (route == null || !route.isActive) return;
    Navigator.of(context)
      ..popUntil((r) => r == route)
      ..pop(cast);
  }

  /// Takes the video texture out of the tree and waits until a frame without
  /// it has been drawn.
  Future<void> _dropVideo() async {
    if (!mounted || !_videoVisible) return;
    setState(() => _videoVisible = false);
    // a hidden or minimized window draws no frame: do not wait forever
    await WidgetsBinding.instance.endOfFrame.timeout(const Duration(milliseconds: 500), onTimeout: () {});
  }

  /// Fullscreen on/off from the player (button, F/F11, double click).
  /// Windows web window mode: the player is fullscreen only (it sits over the
  /// minimized web window); a small player window there makes no sense.
  Future<void> _toggleFullscreen() async {
    if (isDesktop && FullscreenHelper.escapeClosesPlayer) return;
    if (!isDesktop) return FullscreenHelper.toggle();
    if (_resizing || _closing) return;
    _resizing = true;
    final to = !FullscreenHelper.isFullscreen.value;
    appLog('player: fullscreen -> $to');
    try {
      await _dropVideo();
      await FullscreenHelper.set(to);
      // let the window settle at its new size before the texture comes back
      await Future<void>.delayed(const Duration(milliseconds: 250));
    } catch (e) {
      appLog('player: fullscreen: $e');
    } finally {
      _resizing = false;
      if (mounted && !_closing) setState(() => _videoVisible = true);
    }
  }

  Future<void> _onScaleStart(ScaleStartDetails d) async {
    _swipeIsPinch = d.pointerCount > 1;
    _swipeSide = null;
    _pinching = false;
    final size = MediaQuery.sizeOf(context);
    final video = c.videoAspect;
    _pinchFrom = !_swipeIsPinch || video == null || _media3
        ? null
        : switch (_fit) {
            VideoFit.cover => PictureZoom(scale: PictureZoom.coverScale(video, size.aspectRatio)),
            VideoFit.fill => PictureZoom.none,
            _ => _zoom,
          };
    if (_fit == VideoFit.free) return;
    final y = d.localFocalPoint.dy;
    // Leave the screen edges to the system gestures (status/navigation bars).
    if (_swipeIsPinch ||
        !PlayerSettings.swipeGestures ||
        !DeviceControls.supported ||
        y < size.height * 0.08 ||
        y > size.height * 0.92) {
      return;
    }
    final side = d.localFocalPoint.dx < size.width / 2 ? 'brightness' : 'volume';
    try {
      _swipeValue = side == 'brightness' ? await DeviceControls.brightness() : await DeviceControls.volume();
      _swipeSide = side;
    } catch (e) {
      debugPrint('swipe $side unavailable: $e');
    }
  }

  void _onScaleUpdate(ScaleUpdateDetails d) {
    if (d.pointerCount > 1 || _swipeIsPinch) return _pinch(d);
    if (_fit == VideoFit.free) return _zoomTo(_zoom, d, 1);
    final side = _swipeSide;
    if (side == null || d.focalPointDelta.dy.abs() < d.focalPointDelta.dx.abs()) return;
    // A swipe over ~70% of the screen height covers the whole range.
    _swipeValue = (_swipeValue - d.focalPointDelta.dy / (MediaQuery.sizeOf(context).height * 0.7)).clamp(0.0, 1.0);
    final brightness = side == 'brightness';
    if (brightness) {
      _brightnessChanged = true;
      DeviceControls.setBrightness(_swipeValue).catchError((_) {});
      if (PlayerSettings.rememberBrightness) {
        PlayerSettings.lastBrightness = _swipeValue;
        _saveLevels?.cancel();
        _saveLevels = Timer(const Duration(seconds: 1), () => unawaited(PlayerSettings.saveLast()));
      }
    } else {
      DeviceControls.setVolume(_swipeValue).catchError((_) {});
    }
    _level.value = (brightness: brightness, value: _swipeValue);
    _levelTimer?.cancel();
    _levelTimer = Timer(const Duration(milliseconds: 900), () => _level.value = null);
  }

  void _onScaleEnd(ScaleEndDetails d) {
    if (_pinching) _settleZoom();
    _pinching = false;
    _pinchFrom = null;
    _swipeIsPinch = false;
    _swipeSide = null;
  }

  /// The picture follows two fingers, in every mode.
  void _pinch(ScaleUpdateDetails d) {
    final from = _pinchFrom;
    if (from != null) {
      // two fingers resting on the screen are no pinch yet
      if ((d.scale - 1).abs() < 0.04) return;
      _pinchFrom = null;
      _pinching = true;
      _pinchScale = d.scale;
      if (_fit != VideoFit.free) setState(() => _fitMode = VideoFit.contain);
      _zoom = from;
    }
    if (!_pinching) return;
    final factor = d.scale / _pinchScale;
    _pinchScale = d.scale;
    _zoomTo(_zoom, d, factor);
    c.say('${(_zoom.scale * 100).round()}%');
  }

  void _zoomTo(PictureZoom from, ScaleUpdateDetails d, double factor) {
    final video = c.videoAspect;
    if (video == null) return;
    final size = MediaQuery.sizeOf(context);
    Offset part(Offset o) => Offset(o.dx / size.width, o.dy / size.height);
    _zoom = from.pinched(
      factor,
      part(d.focalPointDelta),
      part(d.localFocalPoint) - const Offset(0.5, 0.5),
      video: video,
      screen: size.aspectRatio,
    );
    if (c.pictureMode(stretch: false, panscan: 0)) {
      unawaited(c.setZoom(_zoom));
    } else {
      setState(() {}); // leaving "Lấp đầy" / "Kéo giãn": mode and zoom together, see the LayoutBuilder
    }
  }

  /// Near "Vừa màn hình" or "Lấp đầy" the pinch ends exactly there.
  void _settleZoom() {
    final video = c.videoAspect;
    if (video == null) return;
    final cover = PictureZoom.coverScale(video, MediaQuery.sizeOf(context).aspectRatio);
    if (_zoom.scale < 1.05) {
      _fit = _fit; // back to the plain mode
      c.say(VideoFit.contain.label);
    } else if (_fit != VideoFit.free && cover > 1.05 && (_zoom.scale / cover - 1).abs() < 0.05) {
      _fit = VideoFit.cover;
      c.say(VideoFit.cover.label);
    } else {
      c.say('Phóng to ${(_zoom.scale * 100).round()}%');
    }
  }

  /// Vertical level bar shown while swiping, like Fladder's indicators.
  Widget _levelIndicator() {
    return ValueListenableBuilder<({bool brightness, double value})?>(
      valueListenable: _level,
      builder: (context, level, _) {
        final scheme = Theme.of(context).colorScheme;
        return IgnorePointer(
          child: AnimatedOpacity(
            duration: const Duration(milliseconds: 150),
            opacity: level == null ? 0 : 1,
            child: level == null
                ? const SizedBox.shrink()
                : Align(
                    alignment: level.brightness ? const Alignment(-0.8, 0) : const Alignment(0.8, 0),
                    child: Card(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              level.brightness
                                  ? IconsaxPlusBold.sun_1
                                  : level.value == 0
                                  ? IconsaxPlusBold.volume_cross
                                  : IconsaxPlusBold.volume_high,
                              size: 22,
                            ),
                            const SizedBox(height: 10),
                            SizedBox(
                              height: 140,
                              width: 8,
                              child: RotatedBox(
                                quarterTurns: 3,
                                child: ClipRRect(
                                  borderRadius: BorderRadius.circular(8),
                                  child: LinearProgressIndicator(
                                    value: level.value,
                                    backgroundColor: scheme.onSurface.withValues(alpha: 0.2),
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(height: 10),
                            Text('${(level.value * 100).round()}', style: Theme.of(context).textTheme.labelLarge),
                          ],
                        ),
                      ),
                    ),
                  ),
          ),
        );
      },
    );
  }

  static const _rates = [0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0];
  static String _rateLabel(double r) => r == r.roundToDouble() ? r.toStringAsFixed(0) : '$r';

  /// Playback speed via mpv (pitch is kept by mpv's audio-pitch-correction).
  Future<void> _pickSpeed() async {
    _restartHideTimer();
    final current = c.player.state.rate;
    final picked = await showModalBottomSheet<double>(
      context: context,
      builder: (context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Tốc độ phát', style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final r in _rates)
                    ChoiceChip(
                      label: Text(r == 1 ? '1× (bình thường)' : '${_rateLabel(r)}×'),
                      selected: (current - r).abs() < 0.01,
                      onSelected: (_) => Navigator.pop(context, r),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
    if (picked != null) {
      await c.player.setRate(picked);
      c.say('Tốc độ ${_rateLabel(picked)}×');
    }
  }

  /// Other versions in the library and other sources (addons) for the same movie / episode; picking one keeps the
  /// position and the subtitle choice.
  Future<void> _pickAlternative() async {
    _restartHideTimer();
    unawaited(c.requestAlternatives());
    final picked = await showModalBottomSheet<(String, AltOption)>(
      context: context,
      isScrollControlled: true,
      builder: (context) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.75),
          child: ValueListenableBuilder<bool>(
            valueListenable: c.alternativesLoading,
            builder: (context, loading, _) => ValueListenableBuilder<Alternatives?>(
              valueListenable: c.alternatives,
              builder: (context, alts, _) {
                final text = Theme.of(context).textTheme;
                Widget head(String t) => Padding(
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                      child: Text(t, style: text.titleSmall),
                    );
                Widget tile(String key, AltOption o) => ListTile(
                      dense: true,
                      leading: Icon(o.library ? IconsaxPlusLinear.folder_2 : (o.cached ? IconsaxPlusLinear.flash_1 : IconsaxPlusLinear.cloud), size: 20),
                      title: Text(o.label, maxLines: 2, overflow: TextOverflow.ellipsis),
                      subtitle: o.library ? null : Text(o.cached ? 'Đã cache — mở ngay' : 'Chưa cache — có thể phải chờ'),
                      onTap: () => Navigator.pop(context, (key, o)),
                    );
                return ListView(
                  shrinkWrap: true,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
                      child: Text('Đổi bản / nguồn phát', style: text.titleMedium),
                    ),
                    if (loading || alts == null)
                      const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator()))
                    else ...[
                      if (alts.library.isNotEmpty) head('Bản trong thư viện'),
                      for (final o in alts.library) tile(alts.key, o),
                      if (alts.streams.isNotEmpty) head('Nguồn khác (addon)'),
                      for (final o in alts.streams) tile(alts.key, o),
                      if (alts.library.isEmpty && alts.streams.isEmpty)
                        Padding(
                          padding: const EdgeInsets.all(16),
                          child: Text(alts.message.isNotEmpty ? alts.message : 'Không tìm thấy bản khác cho đúng phim / tập này.'),
                        ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                        child: Text('Giữ vị trí đang xem và phụ đề đã chọn. Phụ đề ngoài có thể lệch thời gian với bản khác — chỉnh độ trễ trong menu phụ đề.',
                            style: text.bodySmall),
                      ),
                    ],
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
    if (picked != null && mounted) await c.pickAlternative(picked.$2, key: picked.$1);
  }

  /// The picked source is not cached: opening it may start a download on the account, so the viewer decides.
  Future<void> _askUncached() async {
    final a = c.altConfirm.value;
    if (a == null || !mounted) return;
    c.altConfirm.value = null;
    if (await confirmUncached(context, a.reason) && mounted) {
      await c.pickAlternative(a.option, key: a.key, confirm: true);
    }
  }

  Future<void> _pickFit() async {
    _restartHideTimer();
    final picked = await showModalBottomSheet<VideoFit>(
      context: context,
      builder: (context) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
              child: Text('Tỉ lệ khung hình', style: Theme.of(context).textTheme.titleMedium),
            ),
            for (final f in VideoFit.values.where((f) => f != VideoFit.free || (_touch && !_media3)))
              ListTile(
                dense: true,
                visualDensity: VisualDensity.compact,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                selected: f == _fit,
                leading: Icon(f == _fit ? IconsaxPlusBold.tick_circle : IconsaxPlusLinear.record, size: 20),
                title: Text(f.label),
                subtitle: Text(f.hint),
                onTap: () => Navigator.pop(context, f),
              ),
          ],
        ),
      ),
    );
    if (picked != null && mounted) {
      appLog('player: fit ${picked.name} (${MediaQuery.sizeOf(context)})');
      _fit = picked;
    }
  }

  void _flashSeek(bool forward, int seconds) {
    _seekFlashTimer?.cancel();
    final previous = _seekFlash.value;
    final total = previous != null && previous.forward == forward ? previous.seconds + seconds : seconds;
    _seekFlash.value = (forward: forward, seconds: total);
    _seekFlashTimer = Timer(const Duration(milliseconds: 700), () {
      if (mounted) _seekFlash.value = null;
    });
  }

  void _seek(int seconds) {
    c.seekRelative(Duration(seconds: seconds));
    _flashSeek(seconds > 0, seconds.abs());
  }

  Future<void> _setVolume(double v) => c.player.setVolume(v.clamp(0, 100));

  void _toggleMute() {
    final vol = c.player.state.volume;
    if (vol > 0) {
      _volumeBeforeMute = vol;
      _setVolume(0);
    } else {
      _setVolume(_volumeBeforeMute ?? 100);
    }
  }

  static final _digits = [
    LogicalKeyboardKey.digit0,
    LogicalKeyboardKey.digit1,
    LogicalKeyboardKey.digit2,
    LogicalKeyboardKey.digit3,
    LogicalKeyboardKey.digit4,
    LogicalKeyboardKey.digit5,
    LogicalKeyboardKey.digit6,
    LogicalKeyboardKey.digit7,
    LogicalKeyboardKey.digit8,
    LogicalKeyboardKey.digit9,
  ];

  int? _digit(LogicalKeyboardKey key) {
    final i = _digits.indexOf(key);
    return i < 0 ? null : i;
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) return KeyEventResult.ignored;
    _guard.touch();
    final key = event.logicalKey;
    final repeat = event is KeyRepeatEvent;
    void act(VoidCallback f) {
      f();
      _showOverlay();
    }

    final stop = _guard.stopped.value;
    if (stop != null && !repeat && (_select.contains(key) || key == LogicalKeyboardKey.space || key == LogicalKeyboardKey.mediaPlayPause)) {
      _resumeFromGuard(stop);
      return KeyEventResult.handled;
    }

    if (isTvDevice) {
      final r = _onTvKey(key, repeat);
      if (r != null) return r;
    }

    if (key == LogicalKeyboardKey.space || key == LogicalKeyboardKey.keyK || key == LogicalKeyboardKey.mediaPlayPause) {
      if (!repeat) act(c.player.playOrPause);
    } else if (key == LogicalKeyboardKey.arrowLeft) {
      act(() => _seek(-5));
    } else if (key == LogicalKeyboardKey.arrowRight) {
      act(() => _seek(5));
    } else if (key == LogicalKeyboardKey.keyJ) {
      act(() => _seek(-PlayerSettings.seekBack));
    } else if (key == LogicalKeyboardKey.keyL) {
      act(() => _seek(PlayerSettings.seekForward));
    } else if (key == LogicalKeyboardKey.arrowUp) {
      act(() => _setVolume(c.player.state.volume + 5));
    } else if (key == LogicalKeyboardKey.arrowDown) {
      act(() => _setVolume(c.player.state.volume - 5));
    } else if (key == LogicalKeyboardKey.keyM) {
      if (!repeat) act(_toggleMute);
    } else if (key == LogicalKeyboardKey.keyF || key == LogicalKeyboardKey.f11) {
      if (!repeat) _toggleFullscreen();
    } else if (key == LogicalKeyboardKey.keyD && !repeat) {
      // diagnostics on / off (also in Cài đặt trình phát)
      setState(() => PlayerSettings.debugOverlay = !PlayerSettings.debugOverlay);
      PlayerSettings.save();
    } else if (key == LogicalKeyboardKey.keyZ) {
      act(() => c.subtitleDelay(-0.1));
    } else if (key == LogicalKeyboardKey.keyX) {
      act(() => c.subtitleDelay(0.1));
    } else if (key == LogicalKeyboardKey.keyS || key == LogicalKeyboardKey.keyV) {
      if (!repeat) act(c.toggleSubtitles);
    } else if (key == LogicalKeyboardKey.pageUp) {
      if (!repeat) act(() => c.chapterStep(-1));
    } else if (key == LogicalKeyboardKey.pageDown) {
      if (!repeat) act(() => c.chapterStep(1));
    } else if (_digit(key) != null && !repeat) {
      // 0-9: jump to 0 %, 10 % … 90 % of the film
      final d = c.player.state.duration;
      if (d > Duration.zero) act(() => c.player.seek(d * (_digit(key)! / 10)));
    } else if (key == LogicalKeyboardKey.keyR) {
      c.moveSubtitles(HardwareKeyboard.instance.isShiftPressed ? -2 : 2);
    } else if (key == LogicalKeyboardKey.keyN && !repeat) {
      if (c.hasNext) act(c.next);
    } else if (key == LogicalKeyboardKey.keyP && !repeat) {
      if (c.hasPrevious) act(c.previous);
    } else if (key == LogicalKeyboardKey.escape) {
      if (isTvDevice && !_overlay) {
        _showOverlay();
      } else if (FullscreenHelper.isFullscreen.value && isDesktop && !FullscreenHelper.escapeClosesPlayer) {
        _toggleFullscreen();
      } else {
        _close();
      }
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  static final _select = {
    LogicalKeyboardKey.select,
    LogicalKeyboardKey.enter,
    LogicalKeyboardKey.numpadEnter,
    LogicalKeyboardKey.gameButtonA,
  };
  static final _arrows = {
    LogicalKeyboardKey.arrowLeft,
    LogicalKeyboardKey.arrowRight,
    LogicalKeyboardKey.arrowUp,
    LogicalKeyboardKey.arrowDown,
  };

  /// TV remote. Controls hidden: ◀ ▶ seek 10 s, OK / ▲ ▼ show the controls with
  /// the play button focused. Controls shown: the D-pad moves between buttons
  /// and OK presses the focused one. Back hides the controls first. null = not
  /// a TV-specific key (fall through to the common keys).
  KeyEventResult? _onTvKey(LogicalKeyboardKey key, bool repeat) {
    if (key == LogicalKeyboardKey.mediaFastForward) {
      _seek(PlayerSettings.seekForward);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.mediaRewind) {
      _seek(-PlayerSettings.seekBack);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.mediaTrackNext) {
      if (!repeat && c.hasNext) c.next();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.mediaTrackPrevious) {
      if (!repeat && c.hasPrevious) c.previous();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.mediaPlay) {
      c.player.play();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.mediaPause) {
      c.player.pause();
      return KeyEventResult.handled;
    }
    final navigable = _arrows.contains(key) || _select.contains(key);
    if (!navigable) return null;
    if (_overlay) {
      _restartHideTimer();
      // nothing focused yet: start on the play button
      if (FocusManager.instance.primaryFocus == _focus) {
        _playFocus.requestFocus();
        return KeyEventResult.handled;
      }
      // let focus traversal / the focused button handle it
      return KeyEventResult.ignored;
    }
    if (key == LogicalKeyboardKey.arrowLeft) {
      _seek(-PlayerSettings.seekBack);
    } else if (key == LogicalKeyboardKey.arrowRight) {
      _seek(PlayerSettings.seekBack);
    } else if (!repeat) {
      // OK takes the button on screen ("Bỏ qua mở đầu"), as the controls are hidden
      final part = _skip?.current.value;
      if (part != null && _select.contains(key)) {
        unawaited(_skip!.skip(part));
        return KeyEventResult.handled;
      }
      if (_select.contains(key)) c.player.playOrPause();
      _showOverlay();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _overlay) _playFocus.requestFocus();
      });
    }
    return KeyEventResult.handled;
  }

  /// Small window: only the picture (and subtitles), no controls.
  void _onPip() {
    if (!mounted) return;
    if (Pip.active.value) {
      _hideTimer?.cancel();
      _shown.value = false;
      setState(() {});
      if (c.initialized) c.raiseSubtitles(false);
      // Android lays the screen out again in the window's shape; on iOS the app does not draw meanwhile, and the window
      // has the film's shape: no black bars for subtitles to sit in
      if (Platform.isIOS) unawaited(c.setPictureMode(null));
    } else {
      setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_locked) return c.say('Màn hình đang khoá, chạm để hiện nút mở');
        // TV remote: first Back shows the info / controls, a second Back (controls shown) leaves
        if (isTvDevice && !_overlay && c.initialized) {
          _showOverlay();
          return;
        }
        _close();
      },
      child: Scaffold(
        backgroundColor: _media3 ? Colors.transparent : Colors.black,
        body: FutureBuilder<void>(
          future: _ready,
          builder: (context, snap) {
            if (snap.hasError) {
              return _ErrorPanel(message: 'Không khởi tạo được trình phát: ${snap.error}', onClose: _close);
            }
            if (snap.connectionState != ConnectionState.done) {
              return const Center(child: CircularProgressIndicator());
            }
            return Focus(autofocus: true, focusNode: _focus, onKeyEvent: _onKey, child: _buildPlayer(context));
          },
        ),
      ),
    );
  }

  Widget _buildPlayer(BuildContext context) {
    return Listener(
      onPointerDown: (_) => _guard.touch(),
      onPointerHover: (_) => _guard.touch(),
      child: _playerStack(context),
    );
  }

  Widget _playerStack(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: _shown,
      builder: (context, shown, child) => MouseRegion(
        cursor: shown ? SystemMouseCursors.basic : SystemMouseCursors.none,
        onHover: _touch ? null : (_) => _showOverlay(),
        onExit: _touch ? null : (_) => _showOverlay(false),
        child: child,
      ),
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (_media3)
            const SizedBox.shrink()
          else if (_videoVisible && c.video != null)
            LayoutBuilder(
              builder: (context, box) {
                // mpv's output has the screen's shape in every mode and mpv fits / crops / stretches inside it:
                // switching modes never resizes the output. The BoxFit below then has nothing left to do, except
                // before a resize is done.
                final aspect = box.maxHeight > 0 ? box.maxWidth / box.maxHeight : null;
                final fit = _fit;
                final pixels = box.biggest * MediaQuery.devicePixelRatioOf(context);
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  c.setPictureMode(aspect, panscan: fit == VideoFit.cover ? 1 : 0, stretch: fit == VideoFit.fill, zoom: _zoom);
                  _picture?.box(pixels);
                });
                return Video(
                  controller: c.video!,
                  controls: NoVideoControls,
                  fill: Colors.black,
                  fit: _fit.boxFit,
                  pauseUponEnteringBackgroundMode: !Platform.isIOS, // see _onIosLifecycle
                  // libass renders every subtitle format inside mpv (styled ASS included).
                  subtitleViewConfiguration: const SubtitleViewConfiguration(visible: false),
                );
              },
            )
          else
            const ColoredBox(color: Colors.black),
          // the waiting circle turns on a layer of its own
          if (!Pip.active.value) ...[_gestureLayer(), RepaintBoundary(child: _centerStatus())],
          if (PlayerSettings.debugOverlay && !Pip.active.value) DebugOverlay(c: c),
          if (!Pip.active.value) _overlayBars(context),
          if (_skip case final skip? when !_locked && !Pip.active.value)
            ValueListenableBuilder<bool>(valueListenable: _shown, builder: (context, shown, _) => SkipButton(session: skip, raised: shown)),
          _seekIndicator(),
          if (_touch) _levelIndicator(),
          ValueListenableBuilder<String?>(
            valueListenable: c.notice,
            builder: (context, message, _) => IgnorePointer(
              child: AnimatedOpacity(
                duration: const Duration(milliseconds: 200),
                opacity: message == null ? 0 : 1,
                child: Align(
                  alignment: const Alignment(0, -0.6),
                  child: message == null
                      ? const SizedBox.shrink()
                      : Card(
                          shape: const StadiumBorder(),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
                            child: Text(message, style: Theme.of(context).textTheme.titleSmall),
                          ),
                        ),
                ),
              ),
            ),
          ),
          ValueListenableBuilder<GuardStop?>(
            valueListenable: _guard.stopped,
            builder: (context, stop, _) => stop == null || Pip.active.value
                ? const SizedBox.shrink()
                : GuardPrompt(stop: stop, onResume: () => _resumeFromGuard(stop), onLeave: _close),
          ),
          ValueListenableBuilder<String?>(
            valueListenable: c.error,
            builder: (context, err, _) => err == null
                ? const SizedBox.shrink()
                : _ErrorPanel(message: err, onRetry: c.retry, onClose: _close, onNext: c.hasNext ? c.next : null, onSwitch: _pickAlternative),
          ),
        ],
      ),
    );
  }

  /// Title bar and control panel. Each fades by itself: one layer over both would be as large as the screen.
  Widget _overlayBars(BuildContext context) {
    final top = _topBar(context), bottom = _bottomPanel(context);
    return ValueListenableBuilder<bool>(
      valueListenable: _shown,
      builder: (context, shown, _) {
        Widget fading(Widget child) =>
            AnimatedOpacity(duration: const Duration(milliseconds: 350), opacity: shown ? 1 : 0, child: child);
        return IgnorePointer(
          ignoring: !shown,
          child: Column(children: [fading(top), const Spacer(), fading(bottom)]),
        );
      },
    );
  }

  Widget _gestureLayer() {
    if (_touch) {
      if (_locked) return LockLayer(onUnlock: () => setState(() => _locked = false));
      return TouchLayer(
        position: () => c.player.state.position,
        duration: () => c.player.state.duration,
        playing: () => c.player.state.playing,
        swipeSeek: PlayerSettings.swipeSeek && _fit != VideoFit.free,
        holdSpeed: PlayerSettings.holdSpeed,
        onSeek: c.player.seek,
        onHold: _onHold,
        onTap: () => _showOverlay(!_overlay),
        // null: a tap need not wait to see whether it becomes a double one
        onDoubleTapDown: !PlayerSettings.doubleTapSeek ? null : (d) {
          final width = MediaQuery.sizeOf(context).width;
          final x = d.localPosition.dx;
          if (x < width * 0.4) {
            _seek(-PlayerSettings.seekBack);
          } else if (x > width * 0.6) {
            _seek(PlayerSettings.seekBack);
          } else {
            c.player.playOrPause();
          }
        },
        // One recognizer for both ([TouchLayer]): Flutter does not combine drag and scale.
        // Two fingers zoom and move the picture, one finger swiping vertically sets
        // brightness (left half) or volume (right half).
        onScaleStart: _onScaleStart,
        onScaleUpdate: _onScaleUpdate,
        onScaleEnd: _onScaleEnd,
      );
    }
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: (d) => _onPress(d.localPosition),
      onTapUp: (_) => _awaitSecondPress(),
    );
  }

  /// The last press of the mouse on the picture, for as long as another one would make it a double click, and whether
  /// the film was playing before it.
  ({Offset at, bool playing})? _press;
  Timer? _pressTimer;

  /// A press on the picture stops or starts the film at once: waiting for a second one first, as a recognizer of both
  /// has to, costs 0.3 s every time. When it does come, the film goes back to what it was doing before the first one.
  void _onPress(Offset at) {
    final first = _press;
    if (first != null && (at - first.at).distance < kDoubleTapSlop) {
      _press = null;
      unawaited(first.playing ? c.player.play() : c.player.pause());
      unawaited(_toggleFullscreen());
      return;
    }
    _press = (at: at, playing: c.player.state.playing);
    _awaitSecondPress();
    unawaited(c.player.playOrPause());
    _showOverlay();
    _focus.requestFocus();
  }

  void _awaitSecondPress() {
    _pressTimer?.cancel();
    _pressTimer = Timer(kDoubleTapTimeout, () => _press = null);
  }

  Widget _centerStatus() {
    final p = c.player;
    return IgnorePointer(
      ignoring: _touch,
      child: StreamBuilder<bool>(
        stream: p.stream.buffering,
        initialData: p.state.buffering,
        builder: (context, buffering) => StreamBuilder<bool>(
          stream: p.stream.playing,
          initialData: p.state.playing,
          builder: (context, playing) => ListenableBuilder(
            listenable: Listenable.merge([c.opening, c.recovering]),
            builder: (context, _) {
              final isPlaying = playing.data ?? false;
              // on pause nothing is being waited for, unless the film is not there yet
              final waiting = c.opening.value || (isPlaying && (buffering.data ?? false));
              return Center(
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    if (waiting)
                      Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const SizedBox(width: 64, height: 64, child: CircularProgressIndicator(strokeWidth: 5)),
                          if (c.recovering.value) ...[
                            const SizedBox(height: 16),
                            Text('Đang lấy lại link phát…', style: Theme.of(context).textTheme.titleMedium),
                          ],
                        ],
                      ),
                    if (!_touch)
                      AnimatedScale(
                        scale: isPlaying || waiting ? 0 : 1,
                        curve: Curves.easeInOutCubicEmphasized,
                        duration: const Duration(milliseconds: 250),
                        child: IconButton.outlined(
                          onPressed: p.play,
                          isSelected: true,
                          iconSize: 65,
                          tooltip: 'Tiếp tục phát',
                          icon: const Icon(IconsaxPlusBold.play),
                        ),
                      ),
                  ],
                ),
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _seekIndicator() {
    return IgnorePointer(
      child: ValueListenableBuilder<({bool forward, int seconds})?>(
        valueListenable: _seekFlash,
        builder: (context, flash, _) => AnimatedOpacity(
          duration: const Duration(milliseconds: 150),
          opacity: flash == null ? 0 : 1,
          child: Align(
            alignment: flash?.forward == false ? const Alignment(-0.6, 0) : const Alignment(0.6, 0),
            child: flash == null
                ? const SizedBox.shrink()
                : Card(
                    shape: const StadiumBorder(),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(flash.forward ? IconsaxPlusLinear.forward : IconsaxPlusLinear.backward),
                          const SizedBox(width: 8),
                          Text(
                            '${flash.forward ? '+' : '-'}${flash.seconds} giây',
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                        ],
                      ),
                    ),
                  ),
          ),
        ),
      ),
    );
  }

  Widget _topBar(BuildContext context) {
    final padding = MediaQuery.paddingOf(context);
    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Colors.black.withValues(alpha: 0.8), Colors.black.withValues(alpha: 0)],
        ),
      ),
      padding: EdgeInsets.fromLTRB(padding.left + 12, padding.top + 12, padding.right + 12, 32),
      child: Row(
        children: [
          IconButton(
            onPressed: _close,
            tooltip: 'Quay lại thư viện',
            icon: const Icon(IconsaxPlusLinear.arrow_left_1, size: 26),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: ValueListenableBuilder<int>(
              valueListenable: c.index,
              builder: (context, i, _) => _Title(title: widget.request.queue[i].title, logo: widget.request.logo),
            ),
          ),
          if (PlayerSettings.dlnaCast && !isTvDevice && !Platform.isIOS)
            IconButton(
              tooltip: 'Phát lên TV (DLNA)',
              onPressed: _castDlna,
              icon: const Icon(IconsaxPlusLinear.screenmirroring),
            ),
          if (_touch && !isTvDevice && MediaQuery.sizeOf(context).width >= 600)
            IconButton(tooltip: 'Khoá màn hình', onPressed: _lock, icon: const Icon(IconsaxPlusLinear.lock_1)),
          IconButton(
            tooltip: 'Hẹn giờ tắt, bỏ qua mở đầu, âm thanh',
            onPressed: () async {
              final skip = _skip;
              if (skip == null) return;
              _hideTimer?.cancel();
              await showMoreSheet(context, c, skip, picture: _picture, onLock: _touch && !isTvDevice ? _lock : null);
              if (mounted && _overlay) _restartHideTimer();
            },
            icon: const Icon(IconsaxPlusLinear.more),
          ),
          IconButton(
            tooltip: 'Cài đặt trình phát',
            onPressed: () async {
              _hideTimer?.cancel();
              await PlayerSettingsScreen.open(context, player: c.player);
              if (!mounted) return;
              setState(() {});
              _restartHideTimer();
            },
            icon: const Icon(IconsaxPlusLinear.setting_2),
          ),
          if (_touch) IconButton(onPressed: _close, tooltip: 'Dừng', icon: const Icon(IconsaxPlusLinear.close_square)),
        ],
      ),
    );
  }

  /// Hands the film (same position) to a DLNA TV, closes the player and opens the TV remote.
  Future<void> _castDlna() async {
    _hideTimer?.cancel();
    final messenger = ScaffoldMessenger.maybeOf(context);
    // still playing on a TV: back to its remote
    final running = DlnaSession.active;
    if (running != null && !running.closed) {
      if (running.media.key == c.current.key) {
        await c.player.pause();
        if (mounted) await DlnaRemoteScreen.open(context, running);
        return;
      }
      // another film: the TV takes this one instead
      await running.close();
    }
    final wasPlaying = c.player.state.playing;
    await c.player.pause();
    if (!mounted) return;
    final tv = await pickDlnaRenderer(context);
    if (tv == null || !mounted) {
      if (wasPlaying && mounted) await c.player.play();
      _restartHideTimer();
      return;
    }
    await _castTo(tv, wasPlaying, messenger);
  }

  /// Opens the current version on [tv]. When the TV cannot play it (4K, HEVC 10-bit, HDR / Dolby Vision on an older
  /// or Full HD set), offers the other versions of the same film / episode, most TV-friendly first; the one picked
  /// is switched to here and sent to the same TV.
  Future<void> _castTo(DlnaRenderer tv, bool wasPlaying, ScaffoldMessengerState? messenger, {bool offerAlt = true}) async {
    final session = DlnaSession(tv, c.dlnaMedia());
    final nav = Navigator.of(context, rootNavigator: true);
    final waiting = DialogRoute<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => PopScope(
        canPop: false, // the TV is being asked: there is nothing to go back to yet
        child: AlertDialog(
          content: Row(children: [
            const CircularProgressIndicator(),
            const SizedBox(width: 20),
            Expanded(child: Text('Đang mở trên ${tv.name}…')),
          ]),
        ),
      ),
    );
    unawaited(nav.push(waiting));
    void done() {
      if (waiting.isActive) nav.removeRoute(waiting);
    }

    try {
      await session.start();
    } on Object catch (e) {
      done();
      await session.close(stopTv: false);
      if (!mounted) return;
      final alt = offerAlt && c.page != null ? await _pickTvVersion(tv) : null;
      if (alt == null || !mounted) {
        messenger?.showSnackBar(SnackBar(content: Text('$e')));
        if (wasPlaying && mounted) await c.player.play();
        return;
      }
      final before = c.dlnaMedia().url;
      await c.pickAlternative(alt.$2, key: alt.$1);
      final until = DateTime.now().add(const Duration(seconds: 45));
      while (mounted && c.dlnaMedia().url == before && DateTime.now().isBefore(until)) {
        await Future<void>.delayed(const Duration(milliseconds: 300));
      }
      if (!mounted) return;
      if (c.dlnaMedia().url == before) {
        messenger?.showSnackBar(const SnackBar(content: Text('Không chuyển được sang bản đã chọn')));
        return;
      }
      await c.player.pause();
      if (mounted) await _castTo(tv, wasPlaying, messenger, offerAlt: false);
      return;
    }
    done();
    if (!mounted || _closing) {
      // left while the TV was being asked: the film was closed, there too
      await session.close();
      return;
    }
    await _close(session);
  }

  /// Other versions of this film / episode for a TV that refused the current one, most TV-friendly first.
  Future<(String, AltOption)?> _pickTvVersion(DlnaRenderer tv) async {
    unawaited(c.requestAlternatives());
    return showModalBottomSheet<(String, AltOption)>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (context) => SafeArea(
        child: ValueListenableBuilder<bool>(
          valueListenable: c.alternativesLoading,
          builder: (context, loading, _) => ValueListenableBuilder<Alternatives?>(
            valueListenable: c.alternatives,
            builder: (context, alts, _) {
              final list = alts == null ? const <AltOption>[] : rankForTv(alts);
              return ListView(
                shrinkWrap: true,
                children: [
                  ListTile(
                    title: Text('${tv.name} không phát được bản này'),
                    subtitle: const Text(
                      'TV đời cũ / Full HD thường không phát được 4K, HEVC 10-bit, HDR hay Dolby Vision. '
                      'Chọn bản khác (trên cùng là bản dễ phát nhất: 1080p / 720p, H.264):',
                    ),
                  ),
                  if (loading || alts == null)
                    const Padding(padding: EdgeInsets.all(20), child: Center(child: CircularProgressIndicator()))
                  else if (list.isEmpty)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                      child: Text(alts.message.isNotEmpty ? alts.message : 'Không có bản khác của phim / tập này.'),
                    )
                  else
                    for (final (i, o) in list.indexed)
                      ListTile(
                        leading: Icon(i == 0 && tvScore(o.label) > 0 ? IconsaxPlusBold.tick_circle : IconsaxPlusLinear.video_square),
                        title: Text(o.label, maxLines: 2, overflow: TextOverflow.ellipsis),
                        subtitle: Text([
                          if (i == 0 && tvScore(o.label) > 0) 'Hợp TV nhất',
                          o.library ? 'Trong kho' : 'Nguồn ngoài',
                        ].join(' · ')),
                        onTap: () => Navigator.pop(context, (alts.key, o)),
                      ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _bottomPanel(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final phone = width < 600;
    final wide = width >= 960;
    // phone held upright (Xem dọc): too narrow for one row of buttons
    final narrow = !isDesktop && width < 700;
    final subtitleBtn = IconButton(
      tooltip: 'Phụ đề',
      onPressed: () => showSubtitleSheet(context, c),
      icon: const Icon(IconsaxPlusLinear.subtitle),
    );
    final audioBtn = IconButton(
      tooltip: 'Âm thanh',
      onPressed: () => showAudioSheet(context, c.player, c.active, onPick: c.rememberAudio),
      icon: const Icon(IconsaxPlusLinear.audio_square),
    );
    final secondary = <Widget>[
      StreamBuilder<double>(
        stream: c.player.stream.rate,
        initialData: c.player.state.rate,
        builder: (context, snap) {
          final rate = snap.data ?? 1;
          return rate == 1
              ? IconButton(
                  tooltip: 'Tốc độ phát',
                  onPressed: _pickSpeed,
                  icon: const Icon(IconsaxPlusLinear.timer_1),
                )
              : TextButton(onPressed: _pickSpeed, child: Text('${_rateLabel(rate)}×'));
        },
      ),
      IconButton(
        tooltip: 'Bản khác / nguồn khác',
        onPressed: _pickAlternative,
        icon: const Icon(IconsaxPlusLinear.arrow_swap_horizontal),
      ),
      IconButton(
        tooltip: 'Tỉ lệ khung hình: ${_fit.label}',
        onPressed: _pickFit,
        icon: const Icon(IconsaxPlusLinear.maximize_3),
      ),
    ];
    // phone / tablet: hold the phone upright for vertical videos (short dramas); landscape stays the default
    // (iPadOS does not let an app turn the screen: the tablet is simply turned by hand)
    final iPad = Platform.isIOS && MediaQuery.sizeOf(context).shortestSide >= 600;
    final rotateBtn = isDesktop || isTvDevice || iPad
        ? null
        : ValueListenableBuilder<bool>(
            valueListenable: FullscreenHelper.portrait,
            builder: (context, up, _) => IconButton(
              tooltip: up ? 'Xem ngang' : 'Xem dọc',
              onPressed: () => FullscreenHelper.setPortrait(!up),
              icon: Icon(up ? IconsaxPlusLinear.rotate_right : IconsaxPlusLinear.mobile),
            ),
          );
    final fullBtn = isDesktop && FullscreenHelper.escapeClosesPlayer
        ? null
        : ValueListenableBuilder<bool>(
            valueListenable: FullscreenHelper.isFullscreen,
            builder: (context, full, _) => IconButton(
              tooltip: full ? 'Thoát toàn màn hình' : 'Toàn màn hình',
              onPressed: _toggleFullscreen,
              icon: Icon(full ? IconsaxPlusLinear.minus_square : IconsaxPlusLinear.maximize_4),
            ),
          );
    final padding = MediaQuery.paddingOf(context);
    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.bottomCenter,
          end: Alignment.topCenter,
          colors: [Colors.black.withValues(alpha: 0.8), Colors.black.withValues(alpha: 0)],
        ),
      ),
      padding: EdgeInsets.fromLTRB(
        padding.left + (phone ? 8 : 16),
        48,
        padding.right + (phone ? 8 : 16),
        padding.bottom + 12,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: EdgeInsets.symmetric(horizontal: phone ? 8 : 12),
            child: _progressSection(context),
          ),
          const SizedBox(height: 8),
          if (narrow) ...[
            // upright phone: play controls on their own row, the rest below (one row would overflow)
            Row(mainAxisAlignment: MainAxisAlignment.center, children: _transportButtons(phone)),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [subtitleBtn, audioBtn, ...secondary, ?rotateBtn],
            ),
          ] else
            Row(
              children: [
                Expanded(
                  flex: 2,
                  child: Row(
                    children: [
                      if (wide)
                        IconButton(
                          tooltip: 'Kiểu chữ phụ đề',
                          onPressed: () => showSubtitleStyleSheet(context, c.player),
                          icon: const Icon(IconsaxPlusLinear.text),
                        ),
                      ValueListenableBuilder<int>(
                        valueListenable: c.chapterCount,
                        builder: (context, n, _) => n < 2 || !wide
                            ? const SizedBox.shrink()
                            : Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  IconButton(
                                    tooltip: 'Chương trước (PgUp)',
                                    onPressed: () => c.chapterStep(-1),
                                    icon: const Icon(IconsaxPlusLinear.backward),
                                  ),
                                  IconButton(
                                    tooltip: 'Chương sau (PgDn)',
                                    onPressed: () => c.chapterStep(1),
                                    icon: const Icon(IconsaxPlusLinear.forward),
                                  ),
                                ],
                              ),
                      ),
                      if (wide) ...[
                        Flexible(child: _trackChip(audio: false)),
                        const SizedBox(width: 4),
                        Flexible(child: _trackChip(audio: true)),
                      ] else ...[
                        subtitleBtn,
                        audioBtn,
                      ],
                    ],
                  ),
                ),
                ..._transportButtons(phone),
                Expanded(
                  flex: 2,
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      if (!_touch)
                        IconButton(onPressed: _close, tooltip: 'Dừng', icon: const Icon(IconsaxPlusLinear.close_square)),
                      const Spacer(),
                      if (!_touch && !phone)
                        _VolumeSlider(player: c.player, onMute: _toggleMute, onChanged: _restartHideTimer),
                      ...secondary,
                      ?rotateBtn,
                      ?fullBtn,
                    ],
                  ),
                ),
              ],
            ),
        ],
      ),
    );
  }

  List<Widget> _transportButtons(bool phone) {
    final small = phone ? 24.0 : 30.0;
    final seek = phone ? 32.0 : 40.0;
    return [
      ValueListenableBuilder<int>(
        valueListenable: c.index,
        builder: (context, i, _) => IconButton(
          tooltip: c.hasPrevious ? widget.request.queue[i - 1].title : null,
          onPressed: c.hasPrevious ? c.previous : null,
          iconSize: small,
          icon: const Icon(IconsaxPlusLinear.previous),
        ),
      ),
      IconButton(
        tooltip: '-${PlayerSettings.seekBack} giây',
        onPressed: () => _seek(-PlayerSettings.seekBack),
        iconSize: seek,
        icon: _SeekIcon(forward: false, seconds: PlayerSettings.seekBack),
      ),
      StreamBuilder<bool>(
        stream: c.player.stream.playing,
        initialData: c.player.state.playing,
        builder: (context, snap) => IconButton.filledTonal(
          focusNode: _playFocus,
          iconSize: phone ? 32 : 38,
          tooltip: snap.data == true ? 'Tạm dừng' : 'Phát',
          onPressed: () {
            c.player.playOrPause();
            _restartHideTimer();
          },
          icon: Icon(snap.data == true ? IconsaxPlusBold.pause : IconsaxPlusBold.play),
        ),
      ),
      IconButton(
        tooltip: '+${PlayerSettings.seekForward} giây',
        onPressed: () => _seek(PlayerSettings.seekForward),
        iconSize: seek,
        icon: _SeekIcon(forward: true, seconds: PlayerSettings.seekForward),
      ),
      ValueListenableBuilder<int>(
        valueListenable: c.index,
        builder: (context, i, _) => IconButton(
          tooltip: c.hasNext ? widget.request.queue[i + 1].title : null,
          onPressed: c.hasNext ? c.next : null,
          iconSize: small,
          icon: const Icon(IconsaxPlusLinear.next),
        ),
      ),
    ].expand((w) => [w, SizedBox(width: phone ? 2 : 6)]).toList()..removeLast();
  }

  Widget _trackChip({required bool audio}) {
    return StreamBuilder<Tracks>(
      stream: c.player.stream.tracks,
      initialData: c.player.state.tracks,
      builder: (context, tracks) => ValueListenableBuilder<ActiveTracks>(
        valueListenable: c.active,
        builder: (context, act, _) {
          final all = tracks.data ?? c.player.state.tracks;
          final String label;
          if (audio) {
            final t = act.audioOf(all);
            label = t == null ? 'Không có' : shortTrackLabel(t.language, t.title ?? 'Audio ${t.id}');
          } else {
            final t = act.subtitleOf(all);
            label = t == null ? 'Tắt' : shortTrackLabel(t.language, t.title ?? 'Phụ đề ${t.id}');
          }
          return ElevatedButton.icon(
            onPressed: () => audio ? showAudioSheet(context, c.player, c.active, onPick: c.rememberAudio) : showSubtitleSheet(context, c),
            icon: Icon(audio ? IconsaxPlusLinear.audio_square : IconsaxPlusLinear.subtitle),
            label: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
          );
        },
      ),
    );
  }

  Widget _progressSection(BuildContext context) {
    final text = Theme.of(context).textTheme;
    // as fine as the bar can be seen to move
    final pixels = View.of(context).physicalSize.width;
    final chapters = _skip?.chapters;
    return FilmClock(
      player: c.player,
      shown: _shown,
      also: chapters,
      builder: (context, clock) {
        PlayerState film() => c.player.state;
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Expanded(
                  child: Live(
                    on: clock,
                    read: () => _endsAt(film()),
                    builder: (_, ends) => Text(ends, style: text.titleMedium?.copyWith(fontWeight: FontWeight.bold)),
                  ),
                ),
                _MediaInfoChips(
                  player: c.player,
                  active: c.active,
                  hdr: c.hdrPlan,
                  onTap: () => showPlaybackInfo(context, c.player, c.active.value),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Live(
              on: clock,
              read: () {
                final s = film();
                final step = s.duration.inMilliseconds / pixels;
                int pixel(Duration d) => step > 0 ? d.inMilliseconds ~/ step : 0;
                return (s.position.inSeconds, pixel(s.position), pixel(s.buffer), s.duration, s.buffering, chapters?.value);
              },
              builder: (context, _) => PlayerProgressBar(
                position: film().position,
                duration: film().duration,
                buffer: film().buffer,
                buffering: film().buffering,
                chapters: chapters?.value ?? const [],
                onSeek: (d) {
                  c.player.seek(d);
                  _restartHideTimer();
                },
                onInteraction: _restartHideTimer,
              ),
            ),
            const SizedBox(height: 4),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Live(
                  on: clock,
                  read: () => film().position.inSeconds,
                  builder: (_, s) => Text(formatDuration(Duration(seconds: s)), style: text.bodyMedium),
                ),
                Live(
                  on: clock,
                  read: () => max(0, (film().duration - film().position).inSeconds),
                  builder: (_, s) => Text('-${formatDuration(Duration(seconds: s))}', style: text.bodyMedium),
                ),
              ],
            ),
          ],
        );
      },
    );
  }

  static String _endsAt(PlayerState s) {
    if (s.duration <= Duration.zero) return '';
    final rate = s.rate <= 0 ? 1.0 : s.rate;
    final left = Duration(milliseconds: ((s.duration - s.position).inMilliseconds / rate).round());
    return 'Kết thúc lúc ${formatClock(DateTime.now().add(left))}';
  }
}

/// "4K · HEVC · HDR10" style chips, like Fladder's media info tag.
class _MediaInfoChips extends StatelessWidget {
  const _MediaInfoChips({required this.player, required this.active, required this.hdr, required this.onTap});
  final Player player;
  final ValueListenable<ActiveTracks> active;

  /// What the HDR pipeline decided: names Dolby Vision (profile and sub-profile), which mpv's params cannot.
  final ValueListenable<HdrPlan?> hdr;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<VideoParams>(
      stream: player.stream.videoParams,
      initialData: player.state.videoParams,
      builder: (context, snap) {
        final v = snap.data ?? player.state.videoParams;
        return ValueListenableBuilder<HdrPlan?>(
          valueListenable: hdr,
          builder: (context, plan, _) => ValueListenableBuilder<ActiveTracks>(
            valueListenable: active,
            builder: (context, act, _) {
              final videoTrack = act.videoOf(player.state.tracks);
              final chips = [
                resolutionLabel(v.w, v.h),
                codecLabel(videoTrack?.codec),
                plan != null && plan.isDolbyVision ? plan.source : hdrLabel(v.primaries, v.gamma),
              ].where((s) => s.isNotEmpty).toList();
              if (chips.isEmpty) return const SizedBox.shrink();
              return InkWell(
                borderRadius: BorderRadius.circular(10),
                onTap: onTap,
                child: Card(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    child: Text(chips.join(' · ')),
                  ),
                ),
              );
            },
          ),
        );
      },
    );
  }
}

class _SeekIcon extends StatelessWidget {
  const _SeekIcon({required this.forward, required this.seconds});
  final bool forward;
  final int seconds;

  @override
  Widget build(BuildContext context) {
    final size = IconTheme.of(context).size ?? 32;
    return Stack(
      alignment: Alignment.center,
      children: [
        Icon(forward ? IconsaxPlusLinear.rotate_right : IconsaxPlusLinear.rotate_left, size: size),
        Text(
          '$seconds',
          style: TextStyle(fontSize: size * 0.3, fontWeight: FontWeight.bold),
        ),
      ],
    );
  }
}

class _VolumeSlider extends StatelessWidget {
  const _VolumeSlider({required this.player, required this.onMute, required this.onChanged});
  final Player player;
  final VoidCallback onMute;
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<double>(
      stream: player.stream.volume,
      initialData: player.state.volume,
      builder: (context, snap) {
        final volume = snap.data ?? 100;
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconButton(
              tooltip: volume == 0 ? 'Bật tiếng' : 'Tắt tiếng',
              onPressed: onMute,
              icon: Icon(
                volume == 0
                    ? IconsaxPlusLinear.volume_cross
                    : volume < 50
                    ? IconsaxPlusLinear.volume_low
                    : IconsaxPlusLinear.volume_high,
              ),
            ),
            SizedBox(
              width: 110,
              child: Slider(
                value: volume.clamp(0, 100),
                max: 100,
                onChanged: (v) {
                  player.setVolume(v);
                  onChanged();
                },
              ),
            ),
          ],
        );
      },
    );
  }
}

class _ErrorPanel extends StatelessWidget {
  const _ErrorPanel({required this.message, required this.onClose, this.onRetry, this.onNext, this.onSwitch});

  /// Nguồn này hỏng: mở danh sách bản khác / nguồn khác của đúng phim / tập.
  final VoidCallback? onSwitch;
  final String message;
  final VoidCallback onClose;
  final VoidCallback? onRetry;
  final VoidCallback? onNext;

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: Colors.black.withValues(alpha: 0.7),
      child: Center(
        child: Card(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(IconsaxPlusLinear.danger, size: 40, color: Theme.of(context).colorScheme.error),
                  const SizedBox(height: 12),
                  Text(message, textAlign: TextAlign.center, style: Theme.of(context).textTheme.titleMedium),
                  const SizedBox(height: 20),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    alignment: WrapAlignment.center,
                    children: [
                      if (onRetry != null)
                        FilledButton.icon(
                          onPressed: onRetry,
                          icon: const Icon(IconsaxPlusLinear.refresh),
                          label: const Text('Thử lại'),
                        ),
                      if (onSwitch != null)
                        FilledButton.icon(
                          onPressed: onSwitch,
                          icon: const Icon(IconsaxPlusLinear.arrow_swap_horizontal),
                          label: const Text('Đổi bản / nguồn'),
                        ),
                      if (onNext != null)
                        FilledButton.tonalIcon(
                          onPressed: onNext,
                          icon: const Icon(IconsaxPlusLinear.next),
                          label: const Text('Tập kế'),
                        ),
                      OutlinedButton.icon(
                        onPressed: onClose,
                        icon: const Icon(IconsaxPlusLinear.arrow_left_1),
                        label: const Text('Về thư viện'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Picture modes: fit / fill (crop) / stretch and fixed display ratios.
enum VideoFit {
  contain('Vừa màn hình', 'Giữ nguyên tỉ lệ, có viền đen', BoxFit.contain),
  cover('Lấp đầy', 'Phóng to cho kín màn hình, cắt bớt mép', BoxFit.cover),
  fill('Kéo giãn', 'Kéo hình cho vừa khít màn hình', BoxFit.fill),
  free('Tự do', 'Đã phóng to thì kéo 1 ngón để di chuyển hình (tắt vuốt tua, độ sáng, âm lượng)', BoxFit.contain);

  const VideoFit(this.label, this.hint, this.boxFit);
  final String label;
  final String hint;
  final BoxFit boxFit;
}

/// Title logo from TMDB (like Fladder's ItemLogo), with the episode/version
/// label underneath; plain text when there is no logo.
class _Title extends StatelessWidget {
  const _Title({required this.title, this.logo});
  final String title;
  final Uri? logo;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final plain = Text(
      title,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: text.headlineSmall?.copyWith(fontWeight: FontWeight.w600),
    );
    final url = logo;
    if (url == null) return plain;
    final maxHeight = (MediaQuery.sizeOf(context).height * 0.14).clamp(36.0, 90.0);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxHeight, maxWidth: 420),
          child: Image.network(
            url.toString(),
            fit: BoxFit.contain,
            alignment: Alignment.centerLeft,
            filterQuality: FilterQuality.medium,
            errorBuilder: (_, _, _) => plain,
            frameBuilder: (_, child, frame, sync) => frame == null && !sync ? plain : child,
          ),
        ),
        const SizedBox(height: 4),
        Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: text.titleSmall),
      ],
    );
  }
}
