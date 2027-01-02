import 'dart:async';
import 'dart:math' show max, min;

import 'package:flutter/services.dart';
import 'package:iconsax_plus/iconsax_plus.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../bridge.dart';
import '../util/format.dart';
import '../util/fullscreen.dart';
import 'alt_confirm.dart';
import 'page_browser.dart';
import 'page_link.dart';
import 'player_host.dart';
import '../util/log.dart';
import 'play_error.dart';
import 'real_tracks.dart';
import 'widgets/live.dart';

/// Một ô: trình phát mpv riêng (giải mã phần cứng), âm lượng riêng. Báo ([look]) khi thứ đang vẽ trên ô đã khác.
class _Tile extends ChangeNotifier {
  _Tile(this.item)
    : player = MultiViewScreen.testPlayer?.call() ?? Player(
        configuration: const PlayerConfiguration(title: 'TorBox STRM', bufferSize: 32 * 1024 * 1024, logLevel: MPVLogLevel.warn),
      );

  QueueItem item;
  final Player player;
  /// Created in [open], after the renderer request is on the player (the native output reads it at creation).
  VideoController? video;

  /// Hình của ô, giữ nguyên một widget: ô dựng lại vì chuyện khác thì phần này đứng yên.
  Widget? picture;
  double volume = 100;
  bool muted = false;
  String? error;
  late Uri url = item.url;
  String? note;
  double rate = 1;

  /// Chip giải mã rồi chép khung hình ra, không vẽ thẳng bề mặt của chip: HEVC / AV1 1080p nằm trong bề mặt cao 1152 dòng,
  /// và bộ vẽ cũ (chế độ này dùng) vẽ luôn phần đệm, thành dải xanh lá ở đáy hình.
  static const decoding = 'auto-copy-safe';

  Object? _seen;
  bool _closed = false;

  void look([Object? _]) {
    final now = (picture, item, error, note, player.state.playing, player.state.buffering);
    if (_closed || now == _seen) return;
    _seen = now;
    notifyListeners();
  }

  @override
  void dispose() {
    _closed = true;
    super.dispose();
  }

  Size _area = Size.zero;

  /// Chỗ của hình trên ô, tính bằng điểm ảnh màn hình. Khung của ô đang chọn dày hơn 1 điểm: chừng đó thì để nguyên.
  void place(Size area) {
    if ((area.width - _area.width).abs() < 6 && (area.height - _area.height).abs() < 6) return;
    _area = area;
    _draw();
  }

  void _draw([Object? _]) {
    final p = player.state.videoParams;
    final (w, h) = (p.rotate ?? 0) % 180 == 0 ? (p.dw ?? 0, p.dh ?? 0) : (p.dh ?? 0, p.dw ?? 0);
    if (_closed || _area.isEmpty || w <= 0 || h <= 0) return;
    unawaited(video?.setOutputSize(MultiViewScreen.drawSize(w, h, _area)).catchError((Object e) => appLog('multiview: cỡ hình: $e')));
  }

  Future<void> open() async {
    final native = player.platform;
    player.stream.playing.listen(look);
    player.stream.buffering.listen(look);
    player.stream.videoParams.listen(_draw);
    if (video == null) {
      if (native is! NativePlayer) return player.open(Media(url.toString())); // test
      try {
        await native.setProperty('user-data/torbox/renderer-request', PlayerHost.desktopRendererRequest(multiView: true));
      } catch (_) {}
      video = VideoController(player, configuration: const VideoControllerConfiguration(hwdec: decoding, enableHardwareAcceleration: true));
      picture = Video(controller: video!, controls: NoVideoControls, fill: Colors.black);
      look();
    }
    if (native is NativePlayer) {
      // như trình phát thường, bộ đệm nhỏ hơn vì 4 luồng cùng lúc
      await native.setProperties(const {
        'force-seekable': 'yes',
        'cache': 'yes',
        'demuxer-max-bytes': '150M',
        'demuxer-max-back-bytes': '40M',
        'network-timeout': '60',
        'cache-pause-wait': '3',
        'demuxer-readahead-secs': '40',
        'sid': 'no',
      });
    }
    player.stream.error.listen((e) {
      final PlayError(:kind, :text) = PlayError.of(e);
      if (kind == PlayErrorKind.link || kind == PlayErrorKind.file) error = text;
      look();
    });
    // it goes on after all: a lost connection that came back
    player.stream.position.listen((p) {
      if (error == null || p <= Duration.zero) return;
      error = null;
      look();
    });
    await player.open(Media(url.toString()));
  }

  /// Chỗ đang xem cuối cùng còn biết: link hỏng thì trình phát báo 0, đổi nguồn lúc đó vẫn phải về đúng chỗ.
  Duration lastPos = Duration.zero;

  /// Lượt đổi nguồn gần nhất: chọn nguồn khác trong lúc chờ thì câu trả lời của lượt trước bỏ đi.
  int altTurn = 0;

  void remember() {
    final s = player.state;
    if (error == null && s.duration > Duration.zero && s.position > Duration.zero) lastPos = s.position;
  }

  /// Đổi sang phim khác, từ đầu hoặc từ chỗ đang xem dở [start].
  Future<void> replace(QueueItem next, {Duration start = Duration.zero}) async {
    lastPos = start;
    item = next;
    url = next.url;
    error = null;
    note = null;
    appLog('multiview: đổi phim -> ${next.title}');
    await player.open(Media(next.url.toString(), start: start > Duration.zero ? start : null));
  }

  /// Đổi bản / nguồn giữa chừng: mở link mới ở vị trí đang xem.
  Future<void> switchTo(Uri u, String label) async {
    remember();
    final pos = lastPos;
    url = u;
    error = null;
    note = 'Chuyển sang: $label';
    appLog('multiview: ${item.title}: đổi nguồn -> $label at ${pos.inSeconds}s');
    await player.open(Media(u.toString(), start: pos > Duration.zero ? pos : null));
  }

  Future<void> applyVolume() => player.setVolume(muted ? 0 : volume);
}

/// Windows, thử nghiệm (ẩn): 2–4 video phát cùng lúc, chia đều màn hình (2 ô: hai nửa; 3–4 ô: lưới 2×2).
/// Mọi ô đều có tiếng; ô đang chọn (viền sáng) nhận phím tua / dừng / phóng to.
class MultiViewScreen extends StatefulWidget {
  const MultiViewScreen({super.key, required this.items, required this.onProgress, required this.onClosed, this.page, this.browser});

  final List<QueueItem> items;

  /// Trang web: danh sách nguồn khác / phụ đề máy chủ, theo khoá file của từng ô.
  final PageLink? page;

  /// Trang web mở ở cửa sổ riêng để duyệt phim cho một ô; null hoặc chưa dùng được thì "Đổi phim" là hộp tìm.
  final PageBrowser? browser;
  final void Function(String key, Duration pos, Duration dur) onProgress;
  final void Function(String key) onClosed;

  @visibleForTesting
  static Player Function()? testPlayer;

  /// Cỡ mpv vẽ hình của một phim nằm trọn trong [area]; null = cỡ của phim, khi phim không to hơn chỗ đó. Vẽ ở cỡ phim rồi để
  /// Flutter thu lại thì bốn phim 4K là bốn khung 4K mỗi lần, mà hình thu nhỏ còn răng cưa.
  @visibleForTesting
  static (int, int)? drawSize(int width, int height, Size area) {
    final k = min(area.width / width, area.height / height);
    if (k >= 1) return null;
    // lẻ một điểm so với ô thì hình nằm giữa lệch nửa điểm, nhoè
    int side(double of, double room) {
      final n = of.round();
      return max(2, (room.round() - n).isOdd ? n - 1 : n);
    }

    return (side(width * k, area.width), side(height * k, area.height));
  }

  @override
  State<MultiViewScreen> createState() => _MultiViewScreenState();
}

class _MultiViewScreenState extends State<MultiViewScreen> {
  late final List<_Tile> _tiles = [for (final it in widget.items) _Tile(it)];
  final _focus = FocusNode();
  int _sel = 0;
  int? _zoom;
  int? _hover;
  Timer? _tick;
  StreamSubscription<Object>? _pageSub;
  final Map<String, Completer<Object>> _waiting = {};
  bool _videoVisible = true;

  /// Ô đang mở trang duyệt phim, và ô đó có đang phát lúc mở không (thôi chọn thì phát tiếp).
  int? _browse;

  /// Bảng chọn đang mở: trang web là cửa sổ riêng nằm trên mọi thứ app vẽ, phải tránh đi.
  int _sheets = 0;
  bool _resizing = false;

  @override
  void initState() {
    super.initState();
    unawaited(FullscreenHelper.set(true));
    for (final t in _tiles) {
      unawaited(
        t.open().catchError((Object e) {
          appLog('multiview: ${t.item.title}: $e');
          if (mounted) setState(() => t.error = '$e');
        }),
      );
    }
    _pageSub = widget.page?.incoming.listen((m) {
      final String? key = switch (m) {
        Alternatives a => 'alts:${a.key}',
        // trang cũ không nhắc lại lựa chọn nào: nhận cho lượt đang chờ của file đó
        AltUrl(token: final k?, :final key) => 'url:$key:$k',
        AltUrl a => _waiting.keys.where((k) => k.startsWith('url:${a.key}:')).lastOrNull,
        SubtitleList l => 'subs:${l.key}',
        SubtitleText t => 'sub:${t.key}:${t.id}',
        MvList l => 'mv:${l.rid}',
        MvItem it => 'mv:${it.rid}',
        _ => null,
      };
      final c = key == null ? null : _waiting.remove(key);
      if (c != null && !c.isCompleted) c.complete(m);
    });
    // tiến độ từng video về máy chủ (Xem tiếp), như trình phát thường
    var n = 0;
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      for (final t in _tiles) {
        t
          ..remember()
          ..look();
      }
      if (++n % 10 == 0) _report();
    });
  }

  void _report() {
    for (final t in _tiles) {
      final s = t.player.state;
      if (s.duration > Duration.zero) widget.onProgress(t.item.key, s.position, s.duration);
    }
  }

  /// Gửi lệnh cho trang rồi chờ câu trả lời đúng ô.
  Future<T?> _ask<T extends Object>(
    String waitKey,
    Map<String, Object?> msg, {
    Duration timeout = const Duration(seconds: 40),
  }) async {
    final link = widget.page;
    if (link == null) return null;
    final c = Completer<Object>();
    _waiting[waitKey] = c;
    await link.send(msg);
    try {
      final r = await c.future.timeout(timeout);
      return r is T ? r : null;
    } on TimeoutException {
      if (identical(_waiting[waitKey], c)) _waiting.remove(waitKey);
      return null;
    }
  }

  void _toast(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text), duration: const Duration(seconds: 3)));
  }

  Future<T?> _sheet<T>(String title, List<(String, T)> options, {String? empty}) {
    return _covering(() => showModalBottomSheet<T>(
      context: context,
      isScrollControlled: true,
      constraints: const BoxConstraints(maxWidth: 720),
      builder: (c) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.of(c).size.height * .7),
          child: ListView(
            shrinkWrap: true,
            children: [
              ListTile(title: Text(title, style: const TextStyle(fontWeight: FontWeight.w600))),
              if (options.isEmpty) ListTile(title: Text(empty ?? 'Không có lựa chọn nào')),
              for (final (label, v) in options) ListTile(title: Text(label), onTap: () => Navigator.pop(c, v)),
            ],
          ),
        ),
      ),
    ));
  }

  /// Đổi bản / nguồn của một ô (bản khác trong kho, nguồn addon, JAV tìm theo mã…).
  Future<void> _alts(_Tile t) async {
    _toast('Đang tìm bản / nguồn khác…');
    final a = await _ask<Alternatives>('alts:${t.item.key}', {'type': 'alts', 'key': t.item.key});
    if (!mounted) return;
    if (a == null) return _toast('Máy chủ không trả lời, thử lại sau');
    final opts = <(String, AltOption)>[
      for (final o in a.library) ('Trong kho · ${o.label}', o),
      for (final o in a.streams) ('${o.cached ? '' : '(chưa cache) '}${o.label}', o),
    ];
    final o = await _sheet('Đổi bản / nguồn · ${t.item.title}', opts, empty: a.message.isEmpty ? 'Không có bản khác' : a.message);
    if (o == null) return;
    if (o.library && o.url != null) {
      await t.switchTo(o.url!, o.label);
    } else if (o.token != null) {
      final u = await _altLink(t, o);
      if (u != null) await t.switchTo(u, o.label);
    }
    if (mounted) setState(() {});
  }

  /// Link của nguồn vừa chọn; null = không lấy được (đã báo), hoặc ô đã sang phim / nguồn khác trong lúc chờ. Nguồn JAV có
  /// thể phải chép về kho trước, gần một phút: ba ô kia và chính ô này vẫn phát trong lúc đó.
  Future<Uri?> _altLink(_Tile t, AltOption o) async {
    final item = t.item;
    final turn = ++t.altTurn;
    bool gone() => !mounted || t.item != item || t.altTurn != turn;
    final before = t.note;
    setState(() => t.note = 'Đang lấy nguồn khác…');
    Uri? url;
    String? failed;
    for (var confirm = false; ; confirm = true) {
      final u = await _ask<AltUrl>('url:${item.key}:${o.token}', {
        'type': 'altPick',
        'key': item.key,
        'token': o.token,
        'label': o.label,
        'confirm': confirm,
      }, timeout: altLinkTimeout);
      if (gone()) return null;
      url = u?.url;
      if (url != null) break;
      if (u != null && u.confirm && !confirm) {
        final agreed = await _covering(() => confirmUncached(context, u.error));
        if (gone()) return null;
        if (agreed) continue;
      } else {
        failed = u == null ? 'máy chủ không trả lời' : u.error;
      }
      break;
    }
    setState(() => t.note = before);
    if (failed != null) _toast('Ô ${_tiles.indexOf(t) + 1}: không lấy được link: ${failed.isEmpty ? 'nguồn không trả link' : failed}');
    return url;
  }

  /// Mở bảng / hộp thoại của app: trang đang duyệt trong ô tránh đi tới khi đóng.
  Future<T> _covering<T>(Future<T> Function() show) async {
    setState(() => _sheets++);
    try {
      return await show();
    } finally {
      _sheets--;
      if (mounted) setState(() {});
    }
  }

  int _rid = 0;

  /// Đổi phim của một ô: mở trang web ở cửa sổ riêng để duyệt như bình thường (mọi ô vẫn phát), bấm ▶ thì phim vào ô đó.
  void _pickFilm(int i) {
    final b = widget.browser;
    final open = _browse;
    if (open != null) _stopBrowse();
    if (open == i) return;
    if (b == null || !b.available) {
      unawaited(_changeFilm(i));
      return;
    }
    setState(() {
      _browse = _sel = i;
      if (_zoom != null) _zoom = i;
    });
    b.begin('ô ${i + 1}', (r) {
      if (!mounted || _browse != i) return;
      _stopBrowse();
      unawaited(_replace(i, r.queue[r.index], start: r.start));
    }, () {
      if (mounted && _browse == i) setState(() => _browse = null);
    });
  }

  void _stopBrowse() {
    if (_browse == null) return;
    setState(() => _browse = null);
    widget.browser?.end();
    _focus.requestFocus();
  }

  Future<void> _replace(int i, QueueItem next, {Duration start = Duration.zero}) async {
    final t = _tiles[i];
    final s = t.player.state;
    if (s.duration > Duration.zero) widget.onProgress(t.item.key, s.position, s.duration);
    widget.onClosed(t.item.key);
    try {
      await t.replace(next, start: start);
    } catch (e) {
      appLog('multiview: ${next.title}: $e');
      t.error = '$e';
    }
    if (mounted) setState(() {});
  }

  /// Không mở được trang trong ô (trang ở cửa sổ riêng, đang lỗi): hộp tìm (trống = Xem tiếp + Danh sách của tôi), chọn → trang trả file sẽ phát.
  Future<void> _changeFilm(int i) async {
    final picked = await showDialog<(String, String)>(context: context, builder: (c) => _FilmPicker(search: _search));
    if (picked == null || !mounted) return;
    _toast('Đang mở ${picked.$2}…');
    final rid = 'r${++_rid}';
    final r = await _ask<MvItem>('mv:$rid', {'type': 'mvResolve', 'rid': rid, 'group': picked.$1, 'title': picked.$2});
    if (!mounted) return;
    final next = r?.item;
    if (next == null) return _toast('Không mở được: ${r?.error.isNotEmpty == true ? r!.error : 'trang không trả lời'}');
    await _replace(i, next);
  }

  Future<List<(String, String, String)>> _search(String q) async {
    final rid = 'r${++_rid}';
    final r = await _ask<MvList>('mv:$rid', {'type': 'mvSearch', 'rid': rid, 'q': q});
    return r?.items ?? const [];
  }

  /// Phụ đề của một ô: tắt / phụ đề trong file / phụ đề máy chủ (tải lên, AIOStreams…).
  Future<void> _subs(_Tile t) async {
    final embedded = t.player.state.tracks.realSubtitles;
    final server = await _ask<SubtitleList>('subs:${t.item.key}', {'type': 'subs', 'key': t.item.key});
    if (!mounted) return;
    final opts = <(String, Object)>[
      ('Tắt phụ đề', 'off'),
      for (final x in embedded) ('Trong file · ${[x.title, x.language].whereType<String>().where((e) => e.isNotEmpty).join(' · ').ifEmpty('rãnh ${x.id}')}', x),
      for (final x in server?.list ?? const <ServerSubtitle>[]) ('Máy chủ · ${x.label}${x.language != null ? ' · ${x.language}' : ''}', x),
    ];
    final pick = await _sheet('Phụ đề · ${t.item.title}', opts);
    if (pick == null) return;
    if (pick == 'off') {
      await t.player.setSubtitleTrack(SubtitleTrack.no());
    } else if (pick is SubtitleTrack) {
      await t.player.setSubtitleTrack(pick);
    } else if (pick is ServerSubtitle) {
      _toast('Đang tải phụ đề…');
      final txt = await _ask<SubtitleText>('sub:${t.item.key}:${pick.id}', {
        'type': 'subGet',
        'key': t.item.key,
        'id': pick.id,
        'lang': pick.language ?? '',
        'label': pick.label,
      });
      if (txt == null) return _toast('Không tải được phụ đề');
      await t.player.setSubtitleTrack(SubtitleTrack.data(txt.text, title: txt.label, language: txt.language));
    }
  }

  /// Âm thanh + tốc độ của một ô.
  Future<void> _audio(_Tile t) async {
    final tracks = t.player.state.tracks.realAudio;
    final opts = <(String, Object)>[
      for (final x in tracks) ('Âm thanh · ${[x.title, x.language].whereType<String>().where((e) => e.isNotEmpty).join(' · ').ifEmpty('rãnh ${x.id}')}', x),
      for (final r in const [0.75, 1.0, 1.25, 1.5, 2.0]) ('Tốc độ ${r}x${r == t.rate ? '  ✓' : ''}', r),
    ];
    final pick = await _sheet('Âm thanh / tốc độ · ${t.item.title}', opts);
    if (pick is AudioTrack) await t.player.setAudioTrack(pick);
    if (pick is double) {
      t.rate = pick;
      await t.player.setRate(pick);
    }
  }

  @override
  void dispose() {
    if (_browse != null) widget.browser?.end();
    _pageSub?.cancel();
    _tick?.cancel();
    _report();
    for (final t in _tiles) {
      widget.onClosed(t.item.key);
      t.dispose();
      unawaited(t.player.dispose());
    }
    _focus.dispose();
    unawaited(FullscreenHelper.exitPlayer());
    super.dispose();
  }

  _Tile get _cur => _tiles[_sel.clamp(0, _tiles.length - 1)];

  /// Window size changes happen without video textures in the window, as in the player: they have hung graphics drivers.
  Future<void> _dropVideo() async {
    setState(() => _videoVisible = false);
    await WidgetsBinding.instance.endOfFrame.timeout(const Duration(milliseconds: 500), onTimeout: () {});
  }

  Future<void> _toggleFullscreen() async {
    if (_resizing || FullscreenHelper.escapeClosesPlayer) return;
    _resizing = true;
    try {
      await _dropVideo();
      await FullscreenHelper.resize(!FullscreenHelper.isFullscreen.value);
    } catch (e) {
      appLog('multiview: fullscreen: $e');
    } finally {
      _resizing = false;
      if (mounted) setState(() => _videoVisible = true);
    }
  }

  Future<void> _close() async {
    if (_resizing) return;
    _resizing = true;
    await _dropVideo();
    try {
      await FullscreenHelper.exitPlayer();
    } catch (e) {
      appLog('multiview: fullscreen: $e');
    }
    if (mounted) Navigator.of(context).pop();
  }

  void _seek(_Tile t, int secs) {
    final s = t.player.state;
    var p = s.position + Duration(seconds: secs);
    if (p < Duration.zero) p = Duration.zero;
    if (s.duration > Duration.zero && p > s.duration) p = s.duration;
    t.player.seek(p);
  }

  void _toggleAll() {
    final anyPlaying = _tiles.any((t) => t.player.state.playing);
    for (final t in _tiles) {
      anyPlaying ? t.player.pause() : t.player.play();
    }
  }

  KeyEventResult _onKey(FocusNode _, KeyEvent e) {
    if (e is! KeyDownEvent && e is! KeyRepeatEvent) return KeyEventResult.ignored;
    final k = e.logicalKey;
    final shift = HardwareKeyboard.instance.isShiftPressed;
    final ctrl = HardwareKeyboard.instance.isControlPressed;
    final digit = {
      LogicalKeyboardKey.digit1: 0,
      LogicalKeyboardKey.digit2: 1,
      LogicalKeyboardKey.digit3: 2,
      LogicalKeyboardKey.digit4: 3,
      LogicalKeyboardKey.numpad1: 0,
      LogicalKeyboardKey.numpad2: 1,
      LogicalKeyboardKey.numpad3: 2,
      LogicalKeyboardKey.numpad4: 3,
    }[k];
    if (digit != null && digit < _tiles.length) {
      setState(() {
        _sel = digit;
        if (_zoom != null) _zoom = digit;
      });
    } else if (k == LogicalKeyboardKey.space) {
      shift ? _cur.player.playOrPause() : _toggleAll();
    } else if (k == LogicalKeyboardKey.arrowLeft) {
      _seek(_cur, shift ? -60 : -10);
    } else if (k == LogicalKeyboardKey.arrowRight) {
      _seek(_cur, shift ? 60 : 30);
    } else if (k == LogicalKeyboardKey.keyM) {
      setState(() {
        if (ctrl) {
          final mute = !_tiles.every((t) => t.muted);
          for (final t in _tiles) {
            t.muted = mute;
            t.applyVolume();
          }
        } else {
          _cur.muted = !_cur.muted;
          _cur.applyVolume();
        }
      });
    } else if (k == LogicalKeyboardKey.enter || k == LogicalKeyboardKey.numpadEnter) {
      setState(() => _zoom = _zoom == null ? _sel : null);
    } else if (k == LogicalKeyboardKey.keyS) {
      _subs(_cur);
    } else if (k == LogicalKeyboardKey.keyC) {
      _pickFilm(_sel.clamp(0, _tiles.length - 1));
    } else if (k == LogicalKeyboardKey.keyA) {
      _alts(_cur);
    } else if (k == LogicalKeyboardKey.keyF) {
      _toggleFullscreen();
    } else if (k == LogicalKeyboardKey.escape) {
      if (_browse != null) {
        _stopBrowse();
      } else if (_zoom != null) {
        setState(() => _zoom = null);
      } else {
        _close();
      }
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final n = _tiles.length;
    Widget tile(int i) => _tileView(i);
    final Widget body;
    if (_zoom != null) {
      body = tile(_zoom!);
    } else if (n == 1) {
      body = tile(0);
    } else if (n == 2) {
      body = Row(
        children: [
          Expanded(child: tile(0)),
          Expanded(child: tile(1)),
        ],
      );
    } else {
      body = Column(
        children: [
          Expanded(
            child: Row(
              children: [
                Expanded(child: tile(0)),
                Expanded(child: tile(1)),
              ],
            ),
          ),
          Expanded(
            child: Row(
              children: [
                Expanded(child: tile(2)),
                Expanded(child: n > 3 ? tile(3) : const ColoredBox(color: Colors.black)),
              ],
            ),
          ),
        ],
      );
    }
    return Scaffold(
      backgroundColor: Colors.black,
      body: Focus(autofocus: true, focusNode: _focus, onKeyEvent: _onKey, child: body),
    );
  }

  Widget _tileView(int i) => ListenableBuilder(listenable: _tiles[i], builder: (_, _) => _tileBody(i));

  Widget _tileBody(int i) {
    final t = _tiles[i];
    final s = t.player.state;
    final selected = i == _sel && _tiles.length > 1;
    final showBar = _hover == i || !s.playing || t.error != null;
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = i),
      onExit: (_) => setState(() => _hover = _hover == i ? null : _hover),
      child: GestureDetector(
        onTap: () {
          setState(() => _sel = i);
          _focus.requestFocus();
        },
        onDoubleTap: () => setState(() {
          _sel = i;
          _zoom = _zoom == null ? i : null;
        }),
        child: Container(
          decoration: BoxDecoration(
            color: Colors.black,
            border: Border.all(color: selected ? const Color(0xFFE50914) : const Color(0xFF111111), width: selected ? 2 : 1),
          ),
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (t.picture case final picture? when _videoVisible)
                LayoutBuilder(
                  builder: (context, box) {
                    final area = box.biggest * MediaQuery.devicePixelRatioOf(context);
                    WidgetsBinding.instance.addPostFrameCallback((_) => t.place(area));
                    return picture;
                  },
                ),
              if (t.error != null)
                Center(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Text(
                      t.error!,
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: Colors.white70),
                    ),
                  ),
                ),
              if (s.buffering && t.error == null) const RepaintBoundary(child: Center(child: CircularProgressIndicator())),
              if (showBar) Positioned(left: 0, right: 0, bottom: 0, child: RepaintBoundary(child: _bar(t))),
              if (i == _browse)
                Align(
                  alignment: Alignment.topCenter,
                  child: Container(
                    margin: const EdgeInsets.only(top: 34),
                    padding: const EdgeInsets.only(left: 14),
                    decoration: BoxDecoration(color: const Color(0xE6141414), borderRadius: BorderRadius.circular(8)),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Flexible(
                          child: Text(
                            'Đang chọn phim khác ở cửa sổ bên ngoài',
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(color: Colors.white, fontSize: 13),
                          ),
                        ),
                        _btn('Thôi chọn', IconsaxPlusLinear.close_circle, _stopBrowse),
                      ],
                    ),
                  ),
                ),
              if (showBar)
                Positioned(
                  left: 10,
                  top: 8,
                  right: 10,
                  child: Text(
                    '${i + 1}. ${t.item.title}${t.note != null ? '  ·  ${t.note}' : ''}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Colors.white, fontSize: 13, shadows: [Shadow(blurRadius: 4)]),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _btn(String tip, IconData icon, VoidCallback onTap) =>
      IconButton(tooltip: tip, visualDensity: VisualDensity.compact, icon: Icon(icon, color: Colors.white, size: 19), onPressed: onTap);

  Widget _bar(_Tile t) {
    final s = t.player.state;
    return Container(
      padding: const EdgeInsets.fromLTRB(6, 18, 10, 6),
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Colors.transparent, Color(0xCC000000)],
        ),
      ),
      child: Row(
        children: [
          IconButton(
            tooltip: s.playing ? 'Dừng' : 'Phát',
            icon: Icon(s.playing ? IconsaxPlusBold.pause : IconsaxPlusBold.play, color: Colors.white, size: 20),
            onPressed: () => t.player.playOrPause(),
          ),
          _btn('Lùi 10 giây', IconsaxPlusLinear.backward_10_seconds, () => _seek(t, -10)),
          _btn('Tới 30 giây', IconsaxPlusLinear.forward_10_seconds, () => _seek(t, 30)),
          Expanded(child: _TimeBar(key: ObjectKey(t), player: t.player)),
          _btn('Phụ đề (S)', IconsaxPlusLinear.subtitle, () => _subs(t)),
          _btn('Âm thanh / tốc độ', IconsaxPlusLinear.music, () => _audio(t)),
          _btn('Đổi bản / nguồn (A)', IconsaxPlusLinear.arrow_swap_horizontal, () => _alts(t)),
          _btn('Đổi phim (C)', IconsaxPlusLinear.video_play, () => _pickFilm(_tiles.indexOf(t))),
          IconButton(
            tooltip: t.muted ? 'Bật tiếng' : 'Tắt tiếng',
            icon: Icon(t.muted ? IconsaxPlusLinear.volume_slash : IconsaxPlusLinear.volume_high, color: Colors.white, size: 20),
            onPressed: () => setState(() {
              t.muted = !t.muted;
              t.applyVolume();
            }),
          ),
          SizedBox(
            width: 90,
            child: Slider(
              value: t.volume,
              max: 100,
              onChanged: (v) => setState(() {
                t.volume = v;
                t.muted = false;
                t.applyVolume();
              }),
            ),
          ),
        ],
      ),
    );
  }
}

/// Giờ và thanh thời gian của một ô. Kéo thì thanh chạy theo tay ngay; phim nhảy theo vài lần mỗi giây, lần cuối khi thả.
class _TimeBar extends StatefulWidget {
  const _TimeBar({super.key, required this.player});
  final Player player;

  @override
  State<_TimeBar> createState() => _TimeBarState();
}

class _TimeBarState extends State<_TimeBar> {
  double? _drag;
  Timer? _next;

  @override
  void dispose() {
    _next?.cancel();
    super.dispose();
  }

  void _seek() {
    if (_drag case final ms?) widget.player.seek(Duration(milliseconds: ms.round()));
  }

  @override
  Widget build(BuildContext context) => FilmClock(
    player: widget.player,
    builder: (context, clock) => Live(
      on: clock,
      read: () => (widget.player.state.position.inSeconds, widget.player.state.duration),
      builder: (context, _) {
        final s = widget.player.state;
        final dur = s.duration.inMilliseconds.toDouble();
        final pos = _drag ?? s.position.inMilliseconds.toDouble();
        return Row(
          children: [
            Text(
              '${formatDuration(Duration(milliseconds: pos.round()))} / ${formatDuration(s.duration)}',
              style: const TextStyle(color: Colors.white70, fontSize: 12),
            ),
            Expanded(
              child: Slider(
                value: min(pos, dur > 0 ? dur : 1),
                max: dur > 0 ? dur : 1,
                onChanged: dur <= 0
                    ? null
                    : (v) {
                        setState(() => _drag = v);
                        if (!(_next?.isActive ?? false)) _next = Timer(const Duration(milliseconds: 250), _seek);
                      },
                onChangeEnd: (v) {
                  _next?.cancel();
                  _seek();
                  setState(() => _drag = null);
                },
              ),
            ),
          ],
        );
      },
    ),
  );
}

/// Hộp chọn phim: ô tìm + danh sách (trống = Xem tiếp + Danh sách của tôi).
class _FilmPicker extends StatefulWidget {
  const _FilmPicker({required this.search});
  final Future<List<(String, String, String)>> Function(String q) search;

  @override
  State<_FilmPicker> createState() => _FilmPickerState();
}

class _FilmPickerState extends State<_FilmPicker> {
  final _q = TextEditingController();
  List<(String, String, String)> _items = const [];
  bool _loading = true;
  int _gen = 0;

  @override
  void initState() {
    super.initState();
    _run('');
  }

  @override
  void dispose() {
    _q.dispose();
    super.dispose();
  }

  Future<void> _run(String q) async {
    final g = ++_gen;
    setState(() => _loading = true);
    final r = await widget.search(q.trim());
    if (!mounted || g != _gen) return;
    setState(() {
      _items = r;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Đổi phim cho ô này'),
      content: SizedBox(
        width: 560,
        height: 460,
        child: Column(
          children: [
            TextField(
              controller: _q,
              autofocus: true,
              decoration: const InputDecoration(hintText: 'Tên phim, mã JAV… (Enter để tìm)', prefixIcon: Icon(IconsaxPlusLinear.search_normal)),
              onSubmitted: _run,
            ),
            const SizedBox(height: 8),
            if (_loading) const LinearProgressIndicator(),
            Expanded(
              child: !_loading && _items.isEmpty
                  ? const Center(child: Text('Không có kết quả'))
                  : ListView(
                      children: [
                        for (final (g, title, sub) in _items)
                          ListTile(
                            dense: true,
                            title: Text(title, maxLines: 2, overflow: TextOverflow.ellipsis),
                            subtitle: sub.isEmpty ? null : Text(sub),
                            onTap: () => Navigator.pop(context, (g, title)),
                          ),
                      ],
                    ),
            ),
          ],
        ),
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Huỷ'))],
    );
  }
}

extension on String {
  String ifEmpty(String other) => isEmpty ? other : this;
}
