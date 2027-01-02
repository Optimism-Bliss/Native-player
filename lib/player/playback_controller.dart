import 'dart:io';
import 'dart:async';
import 'dart:convert';
import 'dart:math' show max, min;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show AppLifecycleListener, AppLifecycleState, WidgetsBinding;
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../bridge.dart';
import '../util/tv_mode.dart';
import '../cast/dlna/session.dart';
import 'embedded_lines.dart';
import 'film_links.dart';
import 'hdr/hdr_pipeline.dart';
import 'hdr/hdr_session.dart';
import 'media3_player.dart';
import 'real_tracks.dart';
import 'subtitle_cues.dart';
import 'subtitle_match.dart';
import 'subtitle_shifts.dart';
import 'subtitle_state.dart';
import 'subtitle_style.dart';
import 'subtitle_tools.dart';
import 'next_up.dart';
import 'page_link.dart';
import 'alt_confirm.dart';
import 'audio_tuning.dart';
import 'picture_zoom.dart';
import 'play_error.dart';
import 'player_host.dart';
import 'player_settings.dart';
import 'resume_point.dart';
import 'series_tracks.dart';
import 'sound_focus.dart';
import 'watch_guard.dart';
import 'watch_sync.dart';
import 'tv_playback_prefs.dart';
import '../util/log.dart';
import '../util/format.dart';

/// Player core for one playback session on the shared [PlayerHost].
///
/// It only knows URLs, positions and tracks. It does not know about WebView,
/// the TorBox library model or Jellyfin. The UI listens to [player] streams
/// and to the notifiers below.
class PlaybackController {
  PlaybackController({required this.request, required this.onProgress, this.page}) : index = ValueNotifier(request.index);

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
  bool _hosted = false;
  Player get player => _host.player;
  VideoController? get video => _host.video;
  bool get isMedia3 => _host.isMedia3;
  ValueListenable<ActiveTracks> get active => _host.active;

  /// Index of the item currently playing in [request.queue].
  final ValueNotifier<int> index;

  /// User-facing error. Playback is stopped while this is non-null.
  final ValueNotifier<String?> error = ValueNotifier(null);

  /// True from asking for a file until its first picture: the player itself has nothing to show for it while the
  /// file's header is read (HDR) and the link is opened.
  final ValueNotifier<bool> opening = ValueNotifier(false);

  /// True while the stable link is being reopened (expired CDN link, network change), until the picture is back.
  final ValueNotifier<bool> recovering = ValueNotifier(false);

  /// HDR10 / Dolby Vision decision for the file now playing (lib/player/hdr); null until the file is open.
  final ValueNotifier<HdrPlan?> hdrPlan = ValueNotifier(null);
  late final HdrSession _hdr;
  SoundFocus? _sound;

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
  final _point = ResumePoint();
  Duration _lastDuration = Duration.zero;
  int _openGeneration = 0;
  bool _disposed = false;

  /// Automatic reopenings since the film last played well for a minute ([_recover]).
  int _reopens = 0;

  /// A reopening is on its way: what the player says meanwhile is about the link that broke.
  bool _reopening = false;

  /// The current file is in the player's hands: what it says about a length is not about the file before.
  bool _given = false;

  /// The first picture of the current file is on the screen ([PlayerHost.pictures]). Media3 says it by not buffering.
  bool get _shown => isMedia3 || _mpvShown;
  bool _mpvShown = false;

  /// Link given to the player last, and whether it ever showed a picture.
  Uri? _openedUrl;
  bool _hadPicture = false;
  DateTime? _pictureAt;

  /// Where the file ended long before its length said ([_onCompleted]).
  Duration? _cutAt;

  /// An external subtitle is being fetched: its link failing is not the film's.
  int _addingSubtitle = 0;

  /// Teardown of the last session. The player is shared: the next session waits for it, so the old one can neither
  /// stop the new film nor put its own settings back over it.
  static Future<void> _previous = Future.value();
  static final Set<PlaybackController> _live = {};
  bool _initialized = false;

  bool get initialized => _initialized;

  @visibleForTesting
  static void resetForTest() {
    _previous = Future.value();
    _live.clear();
  }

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
      start: now > Duration.zero ? now : _point.at,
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

  /// Takes the shared player and starts the film. Completes when the player is there; opening the film goes on after
  /// that, so a slow link holds up neither the controls nor leaving.
  Future<void> init() async {
    // the longest way is to the server: asked while the player is made ready
    FilmLinks.instance.look(_currentUrl);
    await _previous.timeout(const Duration(seconds: 8), onTimeout: () => appLog('player: the last session is slow to end'));
    if (_disposed) return;
    _series = await SeriesTrackChoice.load(_group);
    if (_disposed) return;
    final host = await PlayerHost.get();
    if (_disposed) {
      // closed while the player was being created: the shared one just stays idle
      if (host.isMedia3) await host.player.dispose();
      return;
    }
    _host = host;
    _hosted = true;
    _live.add(this);
    _hdr = HdrSession(_host, hdrPlan);
    // libmpv does what it is told in the order it is told: the film need not wait for its answers
    final settings = _startSettings();
    if (isMedia3) await settings;
    if (_disposed) return;

    _subs
      // picture size known / changed: the bottom of the picture inside mpv's frame moves (letterbox)
      ..add(player.stream.videoParams.listen((_) {
        if (_padAspect != null) unawaited(setZoom(_zoom));
      }))
      ..add(
        player.stream.position.listen((p) {
          // a jump (seek / chapter): report once it settles, not on every step
          final jump = _point.update(p);
          if (opening.value && _point.running && _shown) opening.value = false;
          if (_reopens > 0 && _playsWell) _reopens = 0;
          if (_lastDuration > Duration.zero && _lastDuration - p < const Duration(minutes: 9)) unawaited(_openNextAhead(p));
          if (jump && _lastDuration > Duration.zero) {
            _seekReport?.cancel();
            _seekReport = Timer(const Duration(milliseconds: 1500), () => reportProgress(force: true));
          }
        }),
      )
      ..add(
        player.stream.duration.listen((d) {
          if (d <= Duration.zero || !_given) return; // of the file before
          _lastDuration = d;
          if (!_loadedLogged) {
            _loadedLogged = true;
            // opened on pause: the first picture is all there is to wait for
            if (!player.state.playing) opening.value = recovering.value = false;
            _scaleResume(d);
            appLog('play: file opened after $_t');
            if (!_fileLoaded.isCompleted) _fileLoaded.complete(true);
            _checkShift();
            if (PlayerSettings.clearVoice && !_filtersOn) unawaited(applyAudioFilters());
            unawaited(_readChapters());
          }
        }),
      )
      ..add(
        player.stream.playing.listen((playing) {
          _sync?.setPlaying(playing && !player.state.buffering);
          if (!playing) {
            reportProgress(force: true);
          } else if (player.state.buffering) {
            _watchStall();
          }
        }),
      )
      ..add(player.stream.duration.listen(_checkPlaceholder))
      ..add(player.stream.buffering.listen(_onBuffering))
      ..add(player.stream.error.listen(_onError))
      ..add(
        player.stream.completed.listen((done) {
          // while the next file is being prepared this is still about the previous one
          if (done && error.value == null && _point.opened) _onCompleted();
        }),
      );
    _subs.add(player.stream.tracks.listen((_) => _checkShift()));
    _subs.add(_host.pictures.listen((_) {
      if (_mpvShown || !_given) return;
      _mpvShown = true;
      if (!player.state.buffering) _onBuffering(false);
    }));
    active.addListener(_checkShift);
    serverSubtitleId.addListener(_checkShift);
    final link = page;
    if (link != null) _subs.add(link.incoming.listen(_onPageMessage));
    // nhịp đồng bộ khi đang phát (máy chủ chịu tải nhẹ: ~3 request / phút / người xem)
    _progressTimer = Timer.periodic(const Duration(seconds: 20), (_) {
      if (player.state.playing) reportProgress();
      _prepareNext();
    });
    unawaited(WatchSync.flush());

    if (SoundFocus.needed && !isMedia3) _sound = SoundFocus(player);
    _initialized = true;
    unawaited(_open(start: request.start));
  }

  /// The shared player as every session finds it.
  Future<void> _startSettings() async {
    final native = player.platform;
    try {
      await Future.wait([
        if (native is NativePlayer)
          native.setProperties({
            // Per-file subtitle delay must not leak into the next session.
            'sub-delay': '0',
            'audio-delay': '0',
            'af': '', // see applyAudioFilters
            'sub-speed': '1',
            'sub-visibility': 'yes',
            // settings may have changed since the shared player was created
            ...PlayerHost.userOptions(),
          }),
        // The shared player keeps its speed; every session starts at 1×.
        if (isMedia3 || player.state.rate != 1) player.setRate(1.0),
        // Controls are visible when the player opens.
        raiseSubtitles(true),
        SubtitleStyle.current.apply(player),
      ]);
    } catch (e) {
      appLog('player: settings: $e');
    }
  }

  bool _soundOnly = false;

  /// A film was opened meanwhile whose colours nobody has seen yet.
  bool _unseen = false;

  /// The app is off the screen but the film goes on (media_controls.dart): mpv lets go of the picture, because iOS lets
  /// nothing draw there and Android takes the surface away. False for a film without sound: nothing would be left of it.
  Future<bool> soundOnly(bool on) async {
    if (on == _soundOnly) return true;
    final native = player.platform;
    if (native is! NativePlayer || _disposed) return false;
    if (on && _point.opened && player.state.tracks.realAudio.isEmpty) return false;
    _soundOnly = on;
    if (!on && Platform.isAndroid) {
      // the surface comes back a moment after the app; a decoder opened without one may fail
      for (var i = 0; i < 20 && await prop('wid') == '0'; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      if (_disposed || _soundOnly) return true;
    }
    await _setPicture(native, !on);
    appLog('play: ${on ? 'chỉ phát tiếng' : 'có hình lại'}');
    if (!on && _unseen) {
      _unseen = false;
      unawaited(_hdr.whenPictureUp());
      unawaited(_matchFrameRate());
    }
    return true;
  }

  /// Closed while the app is off the screen: the output opens again only when the app is back, nothing is
  /// to be drawn before that.
  static void _pictureWhenSeen(NativePlayer native) {
    late final AppLifecycleListener wait;
    void back() {
      wait.dispose();
      unawaited(_setPicture(native, true).catchError((Object e) => appLog('player: picture: $e')));
    }

    wait = AppLifecycleListener(onResume: back);
    if (WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) back();
  }

  /// `force-window` keeps mpv's output open without a film (Android): off, it draws nothing at all.
  static Future<void> _setPicture(NativePlayer native, bool on) => native.setProperties({
    if (Platform.isAndroid) 'force-window': on ? 'yes' : 'no',
    'vid': on ? 'auto' : 'no',
  });

  /// A minute of picture without the link breaking again: an earlier interruption is over.
  bool get _playsWell {
    final since = _pictureAt;
    return since != null && player.state.playing && DateTime.now().difference(since) > const Duration(minutes: 1);
  }

  /// Nguồn addon trả video báo lỗi ngắn (StremThru "No Matching File", ~30 giây) khi gói không có đúng tập: coi là lỗi
  /// để màn lỗi hiện nút Đổi bản / nguồn. Chỉ áp cho bản phát từ addon (link không phải /s/ của server).
  void _checkPlaceholder(Duration d) {
    if (_disposed || d <= Duration.zero || d >= const Duration(seconds: 60)) return;
    // bản phát từ addon: không phải link /s/ của server (file trong thư viện) — kể cả bản đổi sang trong trình phát —
    // và không phải file đã tải về máy
    final url = _currentUrl;
    if (!(url.isScheme('http') || url.isScheme('https')) || url.path.contains('/s/')) return;
    appLog('play: addon video only ${d.inSeconds}s — treated as "no matching file"');
    // nothing of the film was seen: the place to go on from is still the one asked for
    _point.opening(_startedAt);
    _stopWith('Nguồn này không có đúng file phim (addon chỉ trả video báo lỗi ${d.inSeconds} giây). Bấm "Đổi bản / nguồn" để chọn bản khác.');
  }

  /// Another version / source picked in the player for a file (key → url); the file keeps its key, so progress and
  /// "Xem tiếp" stay on the library entry.
  final Map<String, Uri> _urlOverride = {};

  /// Name of the file now open, '' when the page did not say (older server).
  String get fileName => _labelOverride[current.key] ?? current.file ?? '';
  final Map<String, String> _labelOverride = {};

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

  /// The source the page is getting a link for.
  AltOption? _pendingAlt;
  Timer? _altTimer;

  /// A picked source is not cached yet: the viewer is asked before the page opens it ([pickAlternative] with
  /// `confirm`).
  final ValueNotifier<AltConfirm?> altConfirm = ValueNotifier(null);

  /// Plays another version / source in place of the current file, from about the same position. [key] is the file the
  /// list was asked for: the next episode may have started while it was open.
  Future<void> pickAlternative(AltOption o, {required String key, bool confirm = false}) async {
    if (key != current.key) return _say('Đã sang tập khác — mở lại "Đổi bản / nguồn"');
    if (o.library && o.url != null) return _switchTo(o.url!, o.label);
    final link = page;
    if (link == null || o.token == null) return;
    _pendingAlt = o;
    _altTimer?.cancel();
    _altTimer = Timer(altLinkTimeout, () {
      if (_disposed || !identical(_pendingAlt, o)) return;
      _pendingAlt = null;
      _say('Không lấy được link: máy chủ không trả lời');
    });
    _say('Đang lấy link nguồn khác… (có bản phải chép về kho, chờ tới một phút)');
    await link.send({'type': 'altPick', 'key': current.key, 'token': o.token, 'label': o.label, 'confirm': confirm});
  }

  Future<void> _switchTo(Uri url, String label) async {
    // sau lỗi phát, player có thể đã về 0 hoặc đang ở clip báo lỗi của addon: dùng vị trí cuối cùng còn biết
    final now = player.state.position;
    final pos = error.value == null && now > Duration.zero ? now : _point.at;
    _urlOverride[current.key] = url;
    _labelOverride[current.key] = label;
    appLog('play: switch source -> $label at ${pos.inSeconds}s');
    _say('Chuyển sang: $label');
    await _open(start: pos > const Duration(seconds: 3) ? pos - const Duration(seconds: 2) : Duration.zero);
  }

  Uri get _currentUrl => _urlOf(current);
  Uri _urlOf(QueueItem item) => _urlOverride[item.key] ?? item.url;
  String _probeKey(QueueItem item) => '${item.key}|${_urlOverride[item.key] ?? ''}';

  late final NextUp _nextUp = NextUp(subtitles: (key) => unawaited(page?.send({'type': 'subs', 'key': key})));

  void _prepareNext() {
    if (!hasNext || !player.state.playing || player.state.buffering || !_point.opened || _lastDuration <= Duration.zero) return;
    final next = request.queue[index.value + 1];
    _nextUp.onProgress(
      left: _lastDuration - player.state.position,
      rate: player.state.rate,
      next: next,
      url: _urlOf(next),
      probeKey: _probeKey(next),
    );
  }

  /// The next episode is open in mpv already, behind this one.
  bool _nextOpen = false;
  bool _openingNext = false;

  /// From here on to the end, in time as watched.
  static const _nextOpenFrom = Duration(minutes: 2);

  /// Towards the end, once mpv has all of this episode, it opens the next one behind it and reads the first half minute:
  /// [_open] then finds it ready (mpv's `prefetch-playlist`). Whatever else is opened instead, mpv lets it go.
  Future<void> _openNextAhead(Duration position) async {
    final left = (_lastDuration - position) * (1 / max(player.state.rate, .25));
    // gone back to an earlier scene: this film is the one to read ahead again
    if (_nextOpen && left > _nextOpenFrom * 2) _nextTaken();
    if (left > _nextOpenFrom || left <= Duration.zero || _nextOpen || _openingNext || !hasNext || !_shown) return;
    final native = player.platform;
    if (native is! NativePlayer || Platform.isIOS || !PlayerSettings.autoNext || WatchGuard.instance.sleepAtEnd.value) return;
    final url = _urlOf(request.queue[index.value + 1]);
    if (!url.path.contains('/s/')) return; // asking an addon for a source may start a download there
    _openingNext = true;
    final generation = _openGeneration;
    bool stale() => _disposed || generation != _openGeneration;
    try {
      final cached = double.tryParse(await prop('demuxer-cache-time')) ?? 0;
      if (stale() || _lastDuration - Duration(seconds: cached.round()) > const Duration(seconds: 3)) return;
      if (await prop('demuxer-cache-idle') != 'yes' || stale()) return;
      final link = await FilmLinks.instance.forPlayer(url, ahead: true);
      if (stale()) return;
      _nextOpen = true;
      // it stays there until it is asked for: [_onCompleted] decides what comes at the end
      await native.setProperties({'keep-open': 'always', 'cache-secs': '30', 'prefetch-playlist': 'yes'});
      if (!stale()) await native.command(['loadfile', link, 'append']);
      appLog('next: mở sẵn trong trình phát');
    } catch (e) {
      appLog('next: $e');
    } finally {
      // not yet: looked at again in a moment, not with every picture
      Timer(const Duration(seconds: 2), () => _openingNext = false);
    }
  }

  /// This film is over or left: mpv goes back to how it reads a film by itself.
  void _nextTaken() {
    if (!_nextOpen) return;
    _nextOpen = false;
    final native = player.platform;
    if (native is NativePlayer) {
      unawaited(native.setProperties({'keep-open': 'yes', 'cache-secs': PlayerHost.cacheSecs, 'prefetch-playlist': 'no'}));
    }
  }

  /// Position the current file was asked to start at.
  Duration _startedAt = Duration.zero;

  /// Opens the current file. [again]: the link broke and is opened once more ([_recover]); everything else is the
  /// viewer's doing and starts with a clean slate.
  Future<void> _open({Duration start = Duration.zero, bool play = true, bool again = false}) async {
    if (_disposed) return;
    final generation = ++_openGeneration;
    bool stale() => _disposed || generation != _openGeneration;
    final item = current;
    if (!again) {
      _reopens = 0;
      _reopening = false;
      recovering.value = false;
    }
    error.value = null;
    opening.value = true;
    _startedAt = start;
    _given = _mpvShown = false;
    _unseen = _soundOnly;
    _point.opening(start, again: again);
    if (!again) _lastDuration = Duration.zero;
    _pictureAt = null;
    _stallTimer?.cancel();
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
    // both belong to the previous file's subtitle
    translator.stop();
    timing.switchedTo(null);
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
    final url = _currentUrl;
    _seriesSubDone = false;
    try {
      if (url != _openedUrl) {
        _openedUrl = url;
        _hadPicture = false;
        _cutAt = null;
        await _leavePreviousFile();
        if (stale()) return;
      }
      _nextTaken();
      if (again) FilmLinks.instance.forget(url);
      // HDR10 / Dolby Vision: the file's own metadata decides the pipeline before the decoder is chosen
      bool alive() => !stale();
      if (_hdr.decidesWhileOpening) {
        _hdr.begin(key: _probeKey(item), url: url, alive: alive, refused: _refuse);
      } else {
        final plan = await _hdr.prepare(key: _probeKey(item), url: url, alive: alive);
        if (plan == null) return; // another file took over
        if (plan.blocked) return _refuse(plan);
        await _hdr.apply(plan);
        if (stale()) return;
      }
      // a film that breaks again and again is opened the plain way: every connection asks the server itself
      final plain = again && _reopens > 1;
      final from = plain ? url.toString() : await FilmLinks.instance.forPlayer(url);
      if (stale() || error.value != null) return;
      final native = player.platform;
      if (native is NativePlayer) {
        unawaited(native.setProperty('stream-lavf-o', PlayerHost.connections(plain: plain)));
        unawaited(_exactSeeks(start <= Duration.zero));
        native.onTracksKnown = () async {
          if (stale()) return;
          await Future.wait([_hdr.tracksKnown(), _chooseTracks(native)]);
        };
      }
      _given = true;
      await player.open(
        Media(
          from,
          start: start > Duration.zero ? start : null,
          extras: {if (_hdr.dovi != null) 'dv': _hdr.dovi!.toMap(), 'dvLater': _hdr.decidesWhileOpening},
        ),
        play: play,
      );
    } catch (e) {
      appLog('play: open: $e');
      if (!stale()) _stopWith('Không phát được: $e');
      return;
    }
    if (stale()) return;
    // refused while the player was being given the film: it may have been told to stop before that
    if (error.value != null) return unawaited(player.stop());
    _reopening = false;
    _takeUp();
    unawaited(_applySeries(generation));
    unawaited(_hdr.whenTracksRead());
    // Reopened after an error with a device subtitle on: load it again.
    final local = localSubtitles.value.where((l) => l.id == reopenLocal).firstOrNull;
    if (local != null) unawaited(selectLocalSubtitle(local));
    final sub = item.subtitle;
    if (sub != null) unawaited(_addFileSubtitle(sub, generation));
  }

  /// Off while a film is opened in its middle: it then goes on from the key frame before the place it was left at, a few
  /// seconds early, instead of fetching and decoding everything from there to that very frame first.
  Future<void> _exactSeeks(bool on) async {
    final native = player.platform;
    if (native is NativePlayer) await native.setProperty('hr-seek', on ? 'yes' : 'no');
  }

  /// The film cannot be shown on this device in its colours.
  void _refuse(HdrPlan plan) {
    appLog('hdr: không phát: ${plan.fallbackReason}');
    _stopWith('${plan.fallbackReason} Bấm "Đổi bản / nguồn" để chọn bản khác.');
  }

  /// The player has the file: what it says counts from here on. It may have said that the film is on already.
  void _takeUp() {
    _point.taken();
    if (_loadedLogged && !player.state.buffering) {
      _onBuffering(false);
    } else {
      _watchStall();
    }
  }

  /// Another file (or another version of it) is next. The one on screen stops right away: it must not play on, or even
  /// run to its end, while the next one is being looked at. libmpv also carries the track numbers picked for one file
  /// over to the next, where the same number is another language.
  Future<void> _leavePreviousFile() async {
    await player.stop();
    if (_disposed) return;
    final native = player.platform;
    if (native is NativePlayer) {
      unawaited(native.setProperties({'aid': 'auto', 'sid': 'auto', 'secondary-sid': 'no'}));
    } else {
      await player.setAudioTrack(AudioTrack.auto());
      await player.setSubtitleTrack(SubtitleTrack.auto());
    }
    if (!_disposed) secondarySubtitle.value = 'no';
  }

  /// Subtitle that came with the play request; it can only be added once the file is loaded.
  Future<void> _addFileSubtitle(SubtitleRef sub, int generation) async {
    try {
      if (!await _fileLoaded.future.timeout(const Duration(seconds: 45))) return;
    } on TimeoutException {
      return;
    }
    if (_disposed || generation != _openGeneration) return;
    _addingSubtitle++;
    try {
      await player.setSubtitleTrack(SubtitleTrack.uri(sub.url.toString(), title: sub.label, language: sub.language));
    } catch (e) {
      appLog('subs: "${sub.label}": $e');
    }
    // its error lines come a moment after
    Timer(const Duration(seconds: 2), () => _addingSubtitle--);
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
  Future<String> prop(String name) => _host.prop(name);
  Future<List<String>> props(List<String> names) => _host.props(names);

  /// Rows about HDR for the diagnostics overlay.
  Future<List<(String, String)>> hdrRows() => _hdr.rows();

  /// The film is shown with brightness / contrast / saturation of its own.
  Future<void> useColours(bool on) => _hdr.colours(on);

  /// Download speed now, the file's average bitrate and seconds buffered: tells a slow
  /// link (speed below bitrate, cache at 0) from a slow decoder.
  Future<String> _netStats() async {
    final [speed, size, dur, cached] = [
      for (final v in await props(['cache-speed', 'file-size', 'duration', 'demuxer-cache-duration'])) double.tryParse(v) ?? 0.0,
    ]; // bytes/s, bytes, s, s
    final rate = size > 0 && dur > 0 ? size * 8 / dur / 1e6 : 0.0;
    return 'tải ${(speed * 8 / 1e6).toStringAsFixed(1)} Mbit/s · phim ${rate.toStringAsFixed(1)} Mbit/s'
        ' · đệm ${cached.toStringAsFixed(0)} s';
  }

  Future<void> _logStream() async {
    final key = current.key;
    var [codec, w, h, hw] = await props(['video-codec', 'width', 'height', 'hwdec-current']);
    // empty until the first frame is decoded: not the same as software decoding
    for (var i = 0; hw.isEmpty && !isMedia3 && i < 15; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 200));
      if (_disposed || current.key != key) return;
      [codec, w, h, hw] = await props(['video-codec', 'width', 'height', 'hwdec-current']);
    }
    final decoder = hw.isEmpty ? 'chưa rõ' : (hw == 'no' ? 'mềm' : hw);
    appLog('play: ${w}x$h $codec · giải mã $decoder · ${await _netStats()}');
  }

  void _onBuffering(bool buffering) {
    // thời gian xem thực không tính lúc chờ dữ liệu
    _sync?.setPlaying(!buffering && player.state.playing);
    _stallTimer?.cancel();
    if (!buffering && !_playingLogged && _shown && _point.opened && player.state.duration > Duration.zero) {
      _playingLogged = true;
      _hadPicture = true;
      _pictureAt = DateTime.now();
      opening.value = false;
      recovering.value = false;
      _point.pictureUp();
      unawaited(_exactSeeks(true));
      appLog('play: picture after $_t');
      unawaited(_logStream());
      unawaited(_hdr.whenPictureUp());
      unawaited(_matchFrameRate());
      _lookAhead();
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
    if (_stalled) _watchStall();
  }

  Timer? _ahead;

  /// "Next episode" may be pressed at any time: where that one is, the server is asked as soon as this one is on.
  /// Getting it ready for real comes near the end ([NextUp]).
  void _lookAhead() {
    _ahead?.cancel();
    if (!hasNext) return;
    final url = _urlOf(request.queue[index.value + 1]);
    if (!url.path.contains('/s/')) return; // asking an addon for a source may start a download there
    _ahead = Timer(const Duration(seconds: 2), () => FilmLinks.instance.look(url, guess: true));
  }

  /// Nothing comes in although something has to: the file is not open yet (whatever the player calls that), or the film
  /// waits for data. On pause an open file needs nothing more.
  bool get _stalled => !_loadedLogged || !_shown || (player.state.buffering && player.state.playing);

  /// A CDN link that expires mid-stream usually shows up as an endless stall rather than an error. Reopens the stable
  /// link at the same position.
  void _watchStall() {
    _stallTimer?.cancel();
    _stallTimer = Timer(const Duration(seconds: 30), () {
      if (_disposed || error.value != null || !_stalled) return;
      _recover(PlayError.of('stall: timed out'), 'stall', play: player.state.playing, healed: () => _loadedLogged && _shown && !player.state.buffering);
    });
  }

  void _onError(String message) {
    if (_disposed || error.value != null) return;
    final e = PlayError.of(message);
    switch (e.kind) {
      case PlayErrorKind.none:
        return;
      case PlayErrorKind.notice:
        _say(e.text);
      case PlayErrorKind.link:
        if (_reopening || _addingSubtitle > 0) return;
        _recover(e, message, play: player.state.playing);
      case PlayErrorKind.file:
        if (_reopening) return;
        appLog('play: $message');
        _stopWith(e.text);
    }
  }

  /// Opens the stable link again where the film was, a little later each time: it gets a fresh CDN link, and a network
  /// that is changing over has time to come back. Gives up with [e] when that does not help: soon for a link that
  /// never showed a picture, later for a film that was playing. [healed]: whether it went on by itself after all.
  Future<void> _recover(PlayError e, String reason, {required bool play, bool Function()? healed}) async {
    if (_disposed || _reopening) return;
    if (_reopens >= (_hadPicture ? 5 : 2)) {
      appLog('play: gave up after $_reopens reopenings ($reason)');
      return _stopWith(e.text);
    }
    final wait = Duration(milliseconds: (1500 << _reopens).clamp(1500, 15000));
    _reopens++;
    _reopening = true;
    _point.hold();
    _stallTimer?.cancel();
    _sync?.setPlaying(false);
    opening.value = recovering.value = true;
    final generation = _openGeneration;
    appLog('play: reopening at ${_point.at.inSeconds}s in ${wait.inMilliseconds} ms, $_reopens ($reason)');
    // play / pause pressed meanwhile is for the film that comes back
    var playing = player.state.playing, wanted = play;
    final presses = player.stream.playing.listen((p) {
      if (p != playing) wanted = playing = p;
    });
    await Future<void>.delayed(wait);
    unawaited(presses.cancel());
    if (_disposed || generation != _openGeneration) return;
    if (healed?.call() ?? false) {
      appLog('play: the link went on by itself');
      _reopening = opening.value = recovering.value = false;
      return _takeUp();
    }
    await _open(start: _point.at, play: wanted, again: true);
  }

  /// Playback cannot go on: the player is stopped (it must not come back to life behind the message).
  void _stopWith(String message) {
    _reopening = false;
    _point.hold();
    _stallTimer?.cancel();
    _sync?.setPlaying(false);
    opening.value = recovering.value = false;
    error.value = message;
    FilmLinks.instance.forget(_currentUrl);
    _openedUrl = null;
    unawaited(player.stop());
  }

  Future<void> retry() => _open(start: _point.at);

  /// The film ended with this much left to play: a connection cut half-way looks like the end of the file.
  Duration? get _leftUnplayed {
    final left = _lastDuration - _point.at;
    return left > const Duration(seconds: 30) && left > _lastDuration * 0.02 ? left : null;
  }

  Future<void> _onCompleted() async {
    if (_leftUnplayed != null) {
      final generation = _openGeneration;
      // after a seek to the very end, the position of the last picture comes a moment later
      await Future<void>.delayed(const Duration(milliseconds: 300));
      if (_disposed || generation != _openGeneration || error.value != null) return;
      final left = _leftUnplayed, before = _cutAt;
      // Going on from there opens the link again. When the file really ends there (its stated length is wrong), it
      // ends at the same place once more, and then that is the end.
      if (left != null && (before == null || (_point.at - before).abs() > const Duration(seconds: 10))) {
        _cutAt = _point.at;
        return _recover(PlayError.of('network'), 'ended ${left.inSeconds}s early', play: true);
      }
    }
    reportProgress(force: true, state: 'ended');
    final more = hasNext && PlayerSettings.autoNext && !stayHere;
    if (!WatchGuard.instance.holdNext(more: more) && more) next();
  }

  /// The next episode does not start by itself after this one: the viewer said so ([SkipSession.stay]).
  bool stayHere = false;

  Future<void> playAt(int i) async {
    if (i < 0 || i >= request.queue.length || i == index.value) return;
    reportProgress(force: true, state: 'stopped');
    stayHere = false;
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
      translator.target.value = message.translateTarget;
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
      // while the viewer reads the list: the versions at its top are the likely ones
      for (final o in message.library.take(3)) {
        FilmLinks.instance.look(o.url!, guess: true);
      }
    } else if (message is AltUrl) {
      final picked = _pendingAlt;
      // the answer for a source picked before another one, or given up on
      if (message.key != current.key || picked == null || (message.token != null && message.token != picked.token)) return;
      _altTimer?.cancel();
      _pendingAlt = null;
      final u = message.url;
      if (u != null) {
        unawaited(_switchTo(u, message.label.isNotEmpty ? message.label : picked.label));
      } else if (message.confirm) {
        altConfirm.value = AltConfirm(key: message.key, option: picked, reason: message.error);
      } else {
        _say('Không dùng được nguồn này: ${message.error}');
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
      unawaited(translator.onAnswer(message));
    } else if (message is SubtitleSync) {
      if (message.key != current.key) return;
      unawaited(timing.onAnswer(message));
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
    _series = c; // for the rest of this queue, even when the page did not say which show it belongs to
    if (_group.isNotEmpty) unawaited(SeriesTrackChoice.save(_group, c));
  }

  /// The same before mpv opens the first decoder, for the tracks inside the file: changed while it plays, the film has
  /// to be fetched again from there on, after a moment in the wrong language. [_applySeries] sees to what is left.
  Future<void> _chooseTracks(NativePlayer native) async {
    final s = _series;
    if (s == null || (!s.hasAudio && s.sub != 'off' && s.sub != 'embedded')) return;
    try {
      final all = [for (final t in jsonDecode(await native.getProperty('track-list')) as List) t as Map<String, Object?>];
      String? text(Map<String, Object?> t, String k) => t[k] is String ? t[k] as String : null;
      Object? pick(String type, String? lang, String? title, int? index) => SeriesTrackChoice.pick(
        all.where((t) => t['type'] == type).toList(), (t) => text(t, 'lang'), (t) => text(t, 'title'), lang, title, index, //
      )?['id'];
      final audio = s.hasAudio ? pick('audio', s.audioLang, s.audioTitle, s.audioIndex) : null;
      final sub = s.sub == 'off' ? 'no' : s.sub == 'embedded' ? pick('sub', s.subLang, s.subTitle, s.subIndex) : null;
      await native.setProperties({if (audio != null) 'aid': '$audio', if (sub != null) 'sid': '$sub'});
    } catch (e) {
      appLog('series: $e');
    }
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
    try {
      if (!await _fileLoaded.future.timeout(const Duration(seconds: 45))) return;
    } on TimeoutException {
      return;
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
    translator.stop();
    timing.switchedTo(sub.id);
    // Tracks loaded from the server are recognised by their title.
    _serverTitle = sub.label;
    _serverTitles.add(sub.label);
    _subTexts[sub.id] = sub.text;
    _switching++;
    var moved = SubtitleShift.none;
    try {
      moved = await _useShift(_shiftId(sub.id));
      await player.setSubtitleTrack(SubtitleTrack.data(sub.text, title: sub.label, language: sub.language));
    } finally {
      _switching--;
    }
    serverSubtitleId.value = sub.id;
    _say('Đã bật phụ đề: ${sub.label}${moved == SubtitleShift.none ? '' : ' (${_asLastTime(moved)})'}');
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
    translator.stop();
    timing.switchedTo(null);
  }

  // ---------------- subtitle translation and timing (subtitle_tools.dart) ----------------

  late final SubtitleTranslator translator = SubtitleTranslator(
    ask: _askAbout,
    position: () => player.state.position,
    show: _showTranslated,
    say: _say,
  );

  late final SubtitleTiming timing = SubtitleTiming(ask: _askAbout, correct: _correctTiming, say: _say);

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
    if (id.startsWith(_trPrefix)) return translator.source ?? _subById(id.substring(_trPrefix.length));
    return _subById(id);
  }

  Future<bool> _askAbout(String type, ServerSubtitle sub, Map<String, Object?> request) async {
    final link = page;
    if (link == null || _disposed) return false;
    final device = sub.id.startsWith('device:');
    final text = _localTexts[sub.id];
    if (device && text == null) return false;
    await link.send({
      'type': type,
      'key': current.key,
      'id': device ? '' : sub.id,
      'lang': sub.language ?? '',
      ...request,
      if (device) 'text': text,
    });
    return true;
  }

  /// Translates the subtitle on screen; again after an error.
  Future<void> translate() async {
    if (translator.source != null) return translator.retry();
    final src = translatableSubtitle;
    if (src == null) return _say('Chọn một phụ đề (máy chủ / trên máy) để dịch');
    await translator.start(src);
  }

  Future<void> fixTiming({bool audio = false}) async {
    final src = syncableSubtitle;
    if (src == null) {
      return _say('Chọn một phụ đề của máy chủ hoặc trên máy để khớp (phụ đề trong file thường đã khớp)');
    }
    if (!player.canMoveSubtitle) return _say(cannotMove);
    await timing.start(src, audio: audio);
  }

  Future<void> _showTranslated(ServerSubtitle src, String srt) async {
    if (_disposed) return;
    final target = translator.target.value ?? 'vi';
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

  Future<void> _correctTiming(double scale, Duration offset) async {
    await _moveSubtitle(SubtitleShift(scale: scale, delay: offset));
    await _rememberShift();
  }

  /// t' = scale·t + delay → mpv: sub-speed = scale, sub-delay = delay.
  Future<void> _moveSubtitle(SubtitleShift s) => player.setProps({
    'sub-speed': s.scale.toStringAsFixed(6),
    'sub-delay': (s.delay.inMilliseconds / 1000).toStringAsFixed(3),
  });

  /// Film and subtitle the shift in use belongs to (subtitle_shifts.dart).
  (String, String)? _shiftOf;

  /// A server subtitle is being put on: what is on screen meanwhile does not count.
  int _switching = 0;

  /// The same film in another version has other timing.
  String get _shiftFilm {
    final other = _urlOverride[current.key];
    return other == null ? current.key : '${current.key}|${other.path}';
  }

  /// An AI translation moves along with its source.
  static String _shiftId(String id) => id.startsWith(_trPrefix) ? id.substring(_trPrefix.length) : id;

  /// The subtitle on screen; null when there is none, or not yet known which.
  String? get _shiftIdNow {
    if (!_loadedLogged || _switching > 0) return null;
    if (serverSubtitleId.value case final id?) return _serverSubtitleOn ? _shiftId(id) : null;
    final t = active.value.subtitleOf(player.state.tracks);
    if (t == null || _serverTitles.contains(t.title)) return null;
    // its number tells apart those with the same name; server subtitles come and go
    final own = player.state.tracks.subtitle.where((x) => !_serverTitles.contains(x.title)).toList();
    return 'in:${t.language ?? ''}|${t.title ?? ''}|${own.indexOf(t)}';
  }

  /// Another subtitle may be on screen: it goes where it was moved to last time, else where the file has it.
  void _checkShift() {
    if (_disposed) return;
    final id = _shiftIdNow;
    if (id == null || _shiftOf == (_shiftFilm, id)) return;
    unawaited(_useShift(id).then((s) {
      if (s != SubtitleShift.none) _say('Phụ đề ${_asLastTime(s)}');
    }));
  }

  static String _asLastTime(SubtitleShift s) =>
      s.scale == 1 ? 'lệch ${formatShift(s.delay)} như lần trước' : 'đã khớp như lần trước';

  /// Returns what was newly applied.
  Future<SubtitleShift> _useShift(String id) async {
    final on = (_shiftFilm, id);
    if (_shiftOf == on) return SubtitleShift.none;
    _shiftOf = on;
    final shift = await SubtitleShifts.of(on.$1, on.$2);
    if (_disposed || _shiftOf != on) return SubtitleShift.none;
    await _moveSubtitle(shift);
    return shift;
  }

  /// The viewer moved the subtitle on screen.
  Future<void> _rememberShift() async {
    final on = _shiftOf;
    if (on == null) return;
    final (scale, delay) = await subtitleTiming();
    if (_shiftOf == on) await SubtitleShifts.save(on.$1, on.$2, SubtitleShift(scale: scale, delay: delay));
  }

  Future<void> setSubtitleDelay(double seconds) async {
    await player.setProps({'sub-delay': seconds.toStringAsFixed(3)});
    await _rememberShift();
  }

  /// Whether the lines of the subtitle on screen can be read: a server / device one, the file of a downloaded film, or
  /// text inside the film.
  bool get canMatchSubtitle => player.canMoveSubtitle && (_serverSubtitleOn || _fileSubtitleOn != null || _embeddedTextOn);

  bool get _embeddedTextOn {
    if (player.platform is! NativePlayer) return false;
    final t = active.value.subtitleOf(player.state.tracks);
    return t != null && !isPictureSubtitle(t.codec);
  }

  /// Only the lines around the place the film is stopped at can be read, not the whole subtitle.
  bool get onlyLinesAround => !_serverSubtitleOn && _fileSubtitleOn == null;

  bool get _serverSubtitleOn => serverSubtitleId.value != null && active.value.subtitle == serverSubtitleTrackId;

  File? get _fileSubtitleOn {
    final sub = current.subtitle;
    if (sub == null || !sub.url.isScheme('file')) return null;
    return active.value.subtitleOf(player.state.tracks)?.title == sub.label ? File.fromUri(sub.url) : null;
  }

  /// Its lines, to pick the one being heard; empty when they cannot be read.
  Future<List<SubtitleCue>> subtitleLines() async {
    if (_serverSubtitleOn) return linesToPick(_subTexts[serverSubtitleId.value] ?? '');
    try {
      final file = _fileSubtitleOn;
      if (file != null) return linesToPick(decodeSubtitle(await file.readAsBytes()));
      return _embeddedTextOn ? tidyLines(await readLinesAround(_Probe(this))) : const [];
    } on IOException catch (e) {
      appLog('subs: $e');
      return const [];
    }
  }

  /// Speed and delay of the subtitle now, as in [_moveSubtitle].
  Future<(double, Duration)> subtitleTiming() async {
    final [speed, delay] = await props(['sub-speed', 'sub-delay']);
    return (double.tryParse(speed) ?? 1, Duration(milliseconds: ((double.tryParse(delay) ?? 0) * 1000).round()));
  }

  /// The line picked was spoken at [heardAt] and is on time with [delay]; the film goes back a little to check.
  Future<void> matchSubtitle(Duration heardAt, Duration delay) async {
    if (!player.canMoveSubtitle) return _say(cannotMove);
    await setSubtitleDelay(delay.inMilliseconds / 1000);
    final before = heardAt - const Duration(seconds: 2);
    await player.seek(before.isNegative ? Duration.zero : before);
    _say('Độ trễ phụ đề: ${formatShift(delay)}');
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

  /// Width / height of the film as it is shown, null until it is known.
  double? get videoAspect {
    final p = player.state.videoParams;
    final turned = p.rotate == 90 || p.rotate == 270;
    final w = turned ? p.dh : p.dw, h = turned ? p.dw : p.dh;
    return w == null || h == null || w <= 0 || h <= 0 ? null : w / h;
  }

  PictureZoom _zoom = PictureZoom.none;
  Map<String, String> _zoomWritten = const {};
  bool _zoomBusy = false;

  /// Pinch zoom on top of "Vừa màn hình". Fingers move faster than mpv takes options: the latest one wins.
  Future<void> setZoom(PictureZoom zoom) async {
    _zoom = zoom;
    if (_zoomBusy || _disposed) return;
    _zoomBusy = true;
    try {
      while (!_disposed) {
        final native = player.platform;
        final want = _zoom.options(videoAspect ?? 1, _padAspect ?? 1);
        if (native is! NativePlayer || mapEquals(want, _zoomWritten)) break;
        await native.setProperties(want);
        _zoomWritten = want;
      }
    } catch (e) {
      appLog('player: zoom: $e');
    } finally {
      _zoomBusy = false;
    }
    await _applySubtitlePosition();
  }

  Future<void> setPictureMode(
    double? screenAspect, {
    double panscan = 0,
    bool stretch = false,
    PictureZoom zoom = PictureZoom.none,
  }) async {
    if (_disposed) return;
    final a = screenAspect == null || !screenAspect.isFinite || screenAspect <= 0 ? null : (screenAspect * 100).round() / 100;
    // the libmpv instance is shared between sessions: the first call always writes the mode of this one
    final mode = !_pictureModeSet || panscan != _panscan || stretch != _stretch;
    final size = a != _padAspect;
    if (!mode && !size && zoom == _zoom) return;
    _pictureModeSet = true;
    _zoom = zoom;
    _padAspect = a;
    _panscan = panscan;
    _stretch = stretch;
    try {
      final native = player.platform;
      if (mode && native is NativePlayer) {
        // together with the zoom: from "Lấp đầy" to a pinch the picture keeps its size
        final z = _zoomWritten = zoom.options(videoAspect ?? 1, a ?? 1);
        await native.setProperties({'keepaspect': stretch ? 'no' : 'yes', 'panscan': '$panscan', ...z});
      }
      if (size) await video?.setPadAspect(a);
      await setZoom(_zoom);
    } catch (e) {
      appLog('player: picture mode: $e');
    }
    await _applySubtitlePosition();
  }

  bool _pictureModeSet = false;

  /// Whether mpv already shows this mode.
  bool pictureMode({required bool stretch, required double panscan}) =>
      _pictureModeSet && _stretch == stretch && _panscan == panscan;

  /// Bottom edge of the picture inside mpv's frame, in % of the frame height (100 = no bars below).
  double get _pictureBottom {
    final a = _padAspect;
    final video = videoAspect;
    if (_stretch || _panscan > 0) return 100; // the picture fills the frame
    if (a == null || video == null) return 100;
    if (a >= video - 0.01) return 100; // bars left / right only
    return min(100, 50 + 50 * (a / video) * _zoom.scale);
  }

  Future<void> _applySubtitlePosition() async {
    if (_disposed) return;
    // sub-pos: 100 = bottom edge of mpv's frame. By default the line sits at the bottom of the picture
    // (above the controls while they are shown); moving it down goes into the black bar below the
    // picture ("Vừa màn hình") down to the bottom of the screen.
    // Media3's subtitles are placed on the whole screen, whatever the shape of the picture.
    final base = isMedia3 ? 100.0 : _pictureBottom;
    final pos = ((_subtitlesRaised ? base - 22 : base) - subOffset.value).clamp(0, 100).round();
    await player.setProps({
      'sub-pos': '$pos',
      // Second (bilingual) line sits just above the main one; an older libmpv has no such option and puts it at the top.
      'secondary-sub-pos': '${(pos - 9 * SubtitleStyle.current.scale).clamp(0, 100).round()}',
    });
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
    await native.setProperties({'secondary-sid': id, 'secondary-sub-visibility': 'yes'});
    secondarySubtitle.value = id;
    await _applySubtitlePosition();
  }



  /// Chapters of the current file (MKV / MP4 chapter list); 0 or 1 hides the chapter buttons.
  final ValueNotifier<int> chapterCount = ValueNotifier(0);

  Future<void> _readChapters() async {
    final n = int.tryParse(await prop('chapters')) ?? 0;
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
    final before = int.tryParse(await prop('chapter')) ?? 0;
    // "back" within the first seconds of a chapter goes to the previous one, like most players
    await _mpv(['add', 'chapter', '$delta']);
    await Future<void>.delayed(const Duration(milliseconds: 150));
    final now = int.tryParse(await prop('chapter')) ?? before;
    final title = await prop('chapter-metadata/title');
    _say('Chương ${now + 1}/${chapterCount.value}${title.isNotEmpty ? ': $title' : ''}');
  }

  /// Sound against picture, for this session (Bluetooth headphones play late).
  final ValueNotifier<Duration> audioDelay = ValueNotifier(Duration.zero);

  Future<void> setAudioDelay(Duration d) async {
    final native = player.platform;
    if (native is! NativePlayer || _disposed) return;
    audioDelay.value = d;
    await native.setProperty('audio-delay', (d.inMilliseconds / 1000).toStringAsFixed(3));
  }

  bool _filtersOn = false;

  /// Only with a file open, and by command: mpv then refuses filters it cannot make and keeps the sound as it is. Set
  /// as an option, a filter missing from this libmpv would leave the next film without any sound.
  /// False when they are not to be had here.
  Future<bool> applyAudioFilters() async {
    final native = player.platform;
    if (native is! NativePlayer || _disposed) return false;
    final want = AudioTuning.filters(clearVoice: PlayerSettings.clearVoice);
    try {
      await native.command(['af', 'set', want]);
    } catch (e) {
      appLog('audio: filters: $e');
    }
    _filtersOn = (await prop('af')).contains('equalizer');
    if (_filtersOn == want.isNotEmpty) return true;
    appLog('audio: filters refused by this libmpv');
    return false;
  }

  static const cannotMove = 'Media3 chỉ dời được phụ đề SRT / VTT của máy chủ hoặc trên máy; phụ đề khác cần mpv (Cài đặt trình phát)';

  /// Subtitle timing, ±100 ms per press.
  Future<void> subtitleDelay(double seconds) async {
    if (!player.canMoveSubtitle) return _say(cannotMove);
    await _mpv(['add', 'sub-delay', seconds.toStringAsFixed(2)]);
    final d = double.tryParse(await prop('sub-delay')) ?? 0;
    await _rememberShift();
    _say('Lệch phụ đề: ${d >= 0 ? '+' : ''}${(d * 1000).round()} ms');
  }

  Future<void> toggleSubtitles() async {
    await _mpv(['cycle', 'sub-visibility']);
    final on = await prop('sub-visibility');
    _say(on == 'no' ? 'Đã ẩn phụ đề' : 'Đã hiện phụ đề');
  }

  /// To the very frame, however far away it is ([PlayerHost.roughFrom]).
  Future<void> seekExactly(Duration to) => switch (player.platform) {
    final NativePlayer p => p.seekExactly(to),
    final Media3Player p => p.seekExactly(to),
    _ => player.seek(to),
  };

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
    if (!_point.reached && state != 'ended') return;
    final pos = _point.at;
    final dur = _lastDuration;
    if (pos < const Duration(seconds: 5) && !force) return;
    if (pos <= Duration.zero && state != 'ended') return;
    final item = current;
    onProgress(item.key, pos, dur);
    final sync = _sync;
    if (sync != null) {
      final st = state ?? (player.state.playing ? 'playing' : 'paused');
      final addon = item.url.path.startsWith('/x/');
      _reported = sync.report(
        key: item.key, mid: item.mid, spec: item.spec, pos: pos, dur: dur, state: st, source: addon ? 'addon' : 'torbox', //
      );
    }
  }

  /// The last report on its way to the server (it never fails: what cannot be sent is kept for later).
  Future<void> _reported = Future.value();

  /// Before the app ends: the place is saved and the player stopped; neither is waited for long.
  static Future<void> saveAndStop() async {
    final open = _live.toList();
    final done = [for (final c in open) c.dispose()]; // reports the last position at once
    await Future.wait([
      ...done,
      for (final c in open) c._reported,
    ]).timeout(const Duration(seconds: 3), onTimeout: () => const []);
    await PlayerHost.stopForQuit();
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
      // asked to start past the end of a shorter source, mpv has already stopped there
      unawaited(player.seek(target).then((_) => _disposed ? null : player.play()));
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
    final fps = double.tryParse(await prop('container-fps')) ?? double.tryParse(await prop('estimated-vf-fps')) ?? 0;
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

  Future<void>? _teardown;

  /// Ends the session: everything it still waits for is dropped at once, the last position is reported, then the
  /// player is stopped. May be called at any time, also while [init] is running. The screen may still be on its way
  /// out: it keeps what it shows.
  Future<void> dispose() {
    final done = _teardown;
    if (done != null) return done;
    final before = _previous, mine = _end();
    return _teardown = _previous = before.then((_) => mine);
  }

  Future<void> _end() async {
    _live.remove(this);
    try {
      if (_initialized) reportProgress(force: true, state: 'stopped');
      _disposed = true;
      _openGeneration++;
      if (!_fileLoaded.isCompleted) _fileLoaded.complete(false);
      for (final t in [_seekReport, _progressTimer, _stallTimer, _noticeTimer, _altTimer, _ahead]) {
        t?.cancel();
      }
      _sound?.close();
      translator.dispose();
      timing.dispose();
      if (_hosted) active.removeListener(_checkShift);
      unawaited(SubtitleShifts.flush());
      for (final s in _subs) {
        unawaited(s.cancel());
      }
      if (_hosted) await _releasePlayer();
    } catch (e, st) {
      appLog('player: teardown: $e\n$st');
    }
  }

  Future<void> _releasePlayer() async {
    // Stop only: the libmpv instance is reused by the next session.
    if (isMedia3) {
      await player.dispose();
    } else {
      await player.stop();
      await player.setAudioTrack(AudioTrack.auto());
      await player.setSubtitleTrack(SubtitleTrack.auto());
      final n = player.platform;
      if (n is NativePlayer) {
        n.onTracksKnown = null;
        // mpv keeps what it has opened ahead until it opens something else
        if (_nextOpen) await n.command(['loadfile', 'memory://', 'replace']);
        _nextTaken();
        await n.setProperty('secondary-sid', 'no');
        if (_soundOnly) _pictureWhenSeen(n);
      }
    }
    await _hdr.restore();
    if (_frameRateChanged) {
      _frameRateChanged = false;
      final hz = await TvPlaybackPrefs.requestFrameRate(0);
      final n = player.platform;
      if (hz != null && n is NativePlayer) await n.setProperty('display-fps-override', hz.toStringAsFixed(3));
    }
  }
}

/// The film on screen, for [readLinesAround].
class _Probe implements SubtitleProbe {
  _Probe(this.c);
  final PlaybackController c;

  @override
  Future<List<String>> props(List<String> names) => c.props(names);

  @override
  Future<void> setProps(Map<String, String> values) => c.player.setProps(values);

  @override
  Future<void> command(List<String> cmd) => c._mpv(cmd);
}
