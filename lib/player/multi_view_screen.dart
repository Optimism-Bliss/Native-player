import 'dart:async';

import 'package:flutter/services.dart';
import 'package:iconsax_plus/iconsax_plus.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../bridge.dart';
import '../util/fullscreen.dart';
import '../util/log.dart';

String _hms(Duration d) {
  final h = d.inHours, m = d.inMinutes % 60, s = d.inSeconds % 60;
  String two(int n) => n.toString().padLeft(2, '0');
  return h > 0 ? '$h:${two(m)}:${two(s)}' : '${two(m)}:${two(s)}';
}

/// Một ô: trình phát mpv riêng (giải mã phần cứng), âm lượng riêng.
class _Tile {
  _Tile(this.item)
    : player = Player(
        configuration: const PlayerConfiguration(title: 'TorBox STRM', bufferSize: 32 * 1024 * 1024, logLevel: MPVLogLevel.warn),
      ) {
    video = VideoController(player, configuration: const VideoControllerConfiguration(enableHardwareAcceleration: true));
  }

  final QueueItem item;
  final Player player;
  late final VideoController video;
  double volume = 100;
  bool muted = false;
  String? error;

  Future<void> open() async {
    final native = player.platform;
    if (native is NativePlayer) {
      // như trình phát thường, bộ đệm nhỏ hơn vì 4 luồng cùng lúc
      for (final (k, v) in const [
        ('force-seekable', 'yes'),
        ('cache', 'yes'),
        ('demuxer-max-bytes', '150M'),
        ('demuxer-max-back-bytes', '40M'),
        ('network-timeout', '60'),
        ('cache-pause-wait', '3'),
        ('demuxer-readahead-secs', '40'),
        ('sid', 'no'),
      ]) {
        try {
          await native.setProperty(k, v);
        } catch (_) {}
      }
    }
    player.stream.error.listen((e) {
      if (e.trim().isNotEmpty) error = e;
    });
    await player.open(Media(item.url.toString()));
  }

  Future<void> applyVolume() => player.setVolume(muted ? 0 : volume);
}

/// Windows, thử nghiệm (ẩn): 2–4 video phát cùng lúc, chia đều màn hình (2 ô: hai nửa; 3–4 ô: lưới 2×2).
/// Mọi ô đều có tiếng; ô đang chọn (viền sáng) nhận phím tua / dừng / phóng to.
class MultiViewScreen extends StatefulWidget {
  const MultiViewScreen({super.key, required this.items, required this.onProgress, required this.onClosed});

  final List<QueueItem> items;
  final void Function(String key, Duration pos, Duration dur) onProgress;
  final void Function(String key) onClosed;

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
    // tiến độ từng video về máy chủ (Xem tiếp), như trình phát thường; vẽ lại thời gian trên ô
    var n = 0;
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      setState(() {});
      if (++n % 10 == 0) _report();
    });
  }

  void _report() {
    for (final t in _tiles) {
      final s = t.player.state;
      if (s.duration > Duration.zero) widget.onProgress(t.item.key, s.position, s.duration);
    }
  }

  @override
  void dispose() {
    _tick?.cancel();
    _report();
    for (final t in _tiles) {
      widget.onClosed(t.item.key);
      unawaited(t.player.dispose());
    }
    _focus.dispose();
    unawaited(FullscreenHelper.exitPlayer());
    super.dispose();
  }

  _Tile get _cur => _tiles[_sel.clamp(0, _tiles.length - 1)];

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
    } else if (k == LogicalKeyboardKey.keyF) {
      FullscreenHelper.toggle();
    } else if (k == LogicalKeyboardKey.escape) {
      if (_zoom != null) {
        setState(() => _zoom = null);
      } else {
        Navigator.of(context).maybePop();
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

  Widget _tileView(int i) {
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
              Video(controller: t.video, controls: NoVideoControls, fill: Colors.black),
              if (t.error != null)
                Center(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Text(
                      'Không phát được: ${t.error}',
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: Colors.white70),
                    ),
                  ),
                ),
              if (s.buffering && t.error == null) const Center(child: CircularProgressIndicator()),
              if (showBar) Positioned(left: 0, right: 0, bottom: 0, child: _bar(t)),
              if (showBar)
                Positioned(
                  left: 10,
                  top: 8,
                  right: 10,
                  child: Text(
                    '${i + 1}. ${t.item.title}',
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

  Widget _bar(_Tile t) {
    final s = t.player.state;
    final dur = s.duration.inMilliseconds.toDouble();
    final pos = s.position.inMilliseconds.toDouble().clamp(0, dur > 0 ? dur : 1).toDouble();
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
          Text('${_hms(s.position)} / ${_hms(s.duration)}', style: const TextStyle(color: Colors.white70, fontSize: 12)),
          Expanded(
            child: Slider(
              value: pos,
              max: dur > 0 ? dur : 1,
              onChanged: dur > 0 ? (v) => t.player.seek(Duration(milliseconds: v.round())) : null,
            ),
          ),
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
