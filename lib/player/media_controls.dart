import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show AppLifecycleListener, AppLifecycleState, WidgetsBinding;
import 'package:media_kit/media_kit.dart' show PlayerState;

import '../bridge.dart';
import '../util/log.dart';
import '../util/tv_mode.dart';
import 'pip.dart';
import 'playback_controller.dart';
import 'player_settings.dart';

/// What the lock screen, the notification and a watch show about the film.
enum LockControls {
  full('Hiện'),
  untitled('Ẩn tên phim'),
  off('Tắt');

  const LockControls(this.label);
  final String label;

  static LockControls parse(String? name) => values.asNameMap()[name] ?? full;
}

/// The film in the controls of the system: lock screen, notification, headphone buttons, watch, car (MediaControls.kt,
/// NowPlaying in AppDelegate.swift), media keys and the panel by the volume of Windows (media_controls.cpp). A film stops when the app leaves the screen; started again from there it plays its
/// sound only, and the picture is back with the app.
class MediaControls {
  MediaControls(this.c, {required this.onPlay, Future<Uint8List> Function(Uri)? fetch, bool? hidden}) : _fetch = fetch ?? _download {
    _hidden = hidden ?? _away(WidgetsBinding.instance.lifecycleState);
    _current = this;
    _channel.setMethodCallHandler((call) => onCall(call.method, call.arguments));
    _lifecycle = AppLifecycleListener(onStateChange: onLifecycle);
    final s = c.player.stream;
    _subs.addAll([
      s.playing.listen((_) => _soon()),
      s.buffering.listen((_) => _soon()),
      s.duration.listen((_) => _soon()),
      s.rate.listen((_) => _soon()),
      s.position.listen(_onPosition),
    ]);
    c.index.addListener(_soon);
    _soon();
    unawaited(_loadPoster());
  }

  /// A TV has its remote and nothing to lock.
  static bool neededOn(String os) => os == 'windows' || ((os == 'android' || os == 'ios') && !isTvDevice);
  static bool get needed => neededOn(Platform.operatingSystem);

  static const _channel = MethodChannel('torboxstrm/controls');
  static MediaControls? _current;

  /// The setting changed while a film is open.
  static void refresh() => _current?._soon();

  final PlaybackController c;

  /// Play pressed: the screen may have a question open ("Bạn vẫn đang xem chứ?").
  final VoidCallback onPlay;
  final Future<Uint8List> Function(Uri) _fetch;
  final List<StreamSubscription<Object?>> _subs = [];
  late final AppLifecycleListener _lifecycle;
  bool _closed = false;

  /// The app is off the screen: other app, home screen, locked. Never on Windows, where a film plays on all the same.
  late bool _hidden;

  static bool _away(AppLifecycleState? s) =>
      !Platform.isWindows &&
      (s == AppLifecycleState.hidden || s == AppLifecycleState.paused || s == AppLifecycleState.detached);

  @visibleForTesting
  void onLifecycle(AppLifecycleState s) {
    // iOS: drawing is allowed again only when the app is active. Android's small window never gets past inactive.
    if (s == AppLifecycleState.inactive && Platform.isIOS) return;
    final hidden = _away(s);
    if (hidden == _hidden) return;
    _hidden = hidden;
    if (!hidden) {
      unawaited(c.soundOnly(false));
    } else if (Platform.isAndroid && c.player.state.playing && _pressed.isRunning && _pressed.elapsed < const Duration(seconds: 5)) {
      // ▶ pressed while the app was just leaving: meant for what comes after it stops the film
      Timer(const Duration(milliseconds: 500), () async {
        if (!_closed && _hidden && !c.player.state.playing && await _ready()) onPlay();
      });
    }
  }

  /// Since the last ▶ from outside.
  final _pressed = Stopwatch();

  void _play() {
    _pressed
      ..reset()
      ..start();
    onPlay();
  }

  /// Something that makes the film play. False: it has no sound, and nothing could be seen of it now.
  Future<bool> _ready() async {
    // iOS: the small window shows the film while the app is away. Android's counts as the app on screen, until locked
    if (!_hidden || (Platform.isIOS && Pip.active.value)) return true;
    if (await c.soundOnly(true)) return true;
    appLog('controls: phim không có tiếng, không phát khi app ở nền');
    return false;
  }

  @visibleForTesting
  Future<void> onCall(String method, [Object? args]) async {
    if (_closed) return;
    appLog('controls: $method${_hidden ? ' (app ở nền)' : ''}');
    final a = args is Map ? args : const {};
    switch (method) {
      case 'play':
        if (await _ready()) _play();
      case 'pause':
        await c.player.pause();
      case 'toggle':
        if (c.player.state.playing) return c.player.pause();
        if (await _ready()) _play();
      case 'next':
        if (c.hasNext && await _ready()) await c.next();
      case 'previous':
        if (c.hasPrevious && await _ready()) await c.previous();
      case 'back':
        await c.seekRelative(Duration(seconds: -PlayerSettings.seekBack));
      case 'forward':
        await c.seekRelative(Duration(seconds: PlayerSettings.seekForward));
      case 'seek':
        if (a['ms'] case final num ms) await c.player.seek(Duration(milliseconds: ms.round()));
    }
  }

  // ---------------- what is shown ----------------

  Timer? _timer;
  final _since = Stopwatch()..start();
  Duration _told = Duration.zero;

  /// The system counts on by itself: told again only after a jump. Windows wants to hear every few seconds.
  void _onPosition(Duration p) {
    final s = c.player.state;
    final expected = _told + (s.playing && !s.buffering ? _since.elapsed * s.rate : Duration.zero);
    if ((p - expected).abs() > const Duration(seconds: 2) || (Platform.isWindows && _since.elapsed > const Duration(seconds: 5))) {
      _soon();
    }
  }

  /// Several changes at once count as one.
  void _soon() {
    if (_closed || (_timer?.isActive ?? false)) return;
    _timer = Timer(const Duration(milliseconds: 100), _tell);
  }

  void _tell() {
    if (_closed) return;
    final setting = PlayerSettings.lockControls;
    if (setting == LockControls.off) {
      _posterSent = false;
      return unawaited(_send('hide'));
    }
    final s = c.player.state;
    _told = s.position;
    _since.reset();
    unawaited(_send('show', describe(c.request, c.index.value, s, hideTitle: setting == LockControls.untitled)));
    if (_poster case final p? when !_posterSent && setting == LockControls.full) {
      _posterSent = true;
      unawaited(_send('poster', p));
    } else if (_posterSent && setting != LockControls.full) {
      _posterSent = false;
      unawaited(_send('poster'));
    }
  }

  @visibleForTesting
  static Map<String, Object?> describe(PlayRequest r, int index, PlayerState s, {bool hideTitle = false}) {
    final title = r.queue[index].title, show = r.title ?? '';
    return {
      'title': hideTitle ? 'Đang phát' : title,
      'show': hideTitle || title.contains(show) ? '' : show,
      'playing': s.playing,
      'buffering': s.buffering,
      'position': s.position.inMilliseconds,
      'duration': s.duration.inMilliseconds,
      'rate': s.rate,
      'next': index + 1 < r.queue.length,
      'previous': index > 0,
      'back': PlayerSettings.seekBack,
      'forward': PlayerSettings.seekForward,
    };
  }

  Uint8List? _poster;
  bool _posterSent = false;

  /// Posters from TMDB only: the others need a login, and are not for a screen everybody can see.
  static Uri? posterUrl(String? path) =>
      path != null && RegExp(r'^/[\w-]+\.(jpg|jpeg|png|webp)$').hasMatch(path) ? Uri.parse('https://image.tmdb.org/t/p/w342$path') : null;

  static Future<Uint8List> _download(Uri url) async {
    final http = HttpClient()..connectionTimeout = const Duration(seconds: 15);
    try {
      final res = await (await http.getUrl(url)).close();
      if (res.statusCode != 200) throw HttpException('HTTP ${res.statusCode}');
      final data = BytesBuilder(copy: false);
      await for (final part in res.timeout(const Duration(seconds: 30))) {
        data.add(part);
        if (data.length > 2 * 1024 * 1024) throw const HttpException('too large');
      }
      return data.takeBytes();
    } finally {
      http.close(force: true);
    }
  }

  Future<void> _loadPoster() async {
    final url = posterUrl(c.request.poster);
    if (url == null) return;
    try {
      _poster = await _fetch(url);
      _soon();
    } catch (e) {
      appLog('controls: poster: $e');
    }
  }

  Future<void> _send(String method, [Object? args]) async {
    try {
      await _channel.invokeMethod<void>(method, args);
    } catch (e) {
      appLog('controls: $method: $e');
    }
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _timer?.cancel();
    _lifecycle.dispose();
    for (final s in _subs) {
      unawaited(s.cancel());
    }
    c.index.removeListener(_soon);
    // the next film's may be there already
    if (!identical(_current, this)) return;
    _current = null;
    unawaited(_send('hide'));
  }
}
