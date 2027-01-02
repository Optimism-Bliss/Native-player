import 'dart:async';

import 'package:iconsax_plus/iconsax_plus.dart';
import 'package:material_ui/material_ui.dart';

import '../../util/format.dart';
import '../playback_controller.dart';
import '../subtitle_cues.dart';
import '../subtitle_match.dart';

/// Lines the subtitle up with the sound (subtitle_match.dart). The film stops while the line is being picked and goes
/// on from just before it.
Future<void> showSubtitleMatchSheet(BuildContext context, PlaybackController c) async {
  final film = c.current.key;
  // inside the film: read once it is stopped at the line
  final lines = c.onlyLinesAround ? null : await c.subtitleLines();
  if (lines != null && lines.isEmpty) return c.say('Không đọc được từng câu của phụ đề này');
  if (!context.mounted) return;
  var resume = false;
  final picked = await showModalBottomSheet<(Duration, Duration)>(
    context: context,
    isScrollControlled: true,
    // the picture stays bright: the viewer watches it to catch a line
    barrierColor: Colors.transparent,
    builder: (context) => _MatchSheet(c: c, lines: lines, onHold: (hold) => resume = hold),
  );
  // the next episode may have started meanwhile
  if (c.current.key != film) return;
  if (picked case (final heardAt, final d)) await c.matchSubtitle(heardAt, d);
  if (resume) await c.player.play();
}

class _MatchSheet extends StatefulWidget {
  const _MatchSheet({required this.c, required this.lines, required this.onHold});
  final PlaybackController c;
  /// Null: read at the place the film is stopped at.
  final List<SubtitleCue>? lines;

  /// Whether the film was stopped here and has to go on afterwards.
  final ValueChanged<bool> onHold;

  @override
  State<_MatchSheet> createState() => _MatchSheetState();
}

class _MatchSheetState extends State<_MatchSheet> {
  PlaybackController get c => widget.c;

  late final StreamSubscription<Duration> _sub;

  /// Since the player last told its position: Media3 does so every half second only.
  final _since = Stopwatch()..start();

  /// Position when the finger went down, before the button counts as pressed.
  Duration? _down;
  SubtitleMatch? _match;
  bool _held = false, _reading = false;

  /// Why there is nothing to pick from.
  String? _problem;

  @override
  void initState() {
    super.initState();
    _sub = c.player.stream.position.listen((_) => _since.reset());
  }

  @override
  void dispose() {
    _sub.cancel();
    super.dispose();
  }

  Duration get _now {
    final s = c.player.state;
    if (!s.playing || s.buffering) return s.position;
    final late = _since.elapsed > const Duration(seconds: 1) ? Duration.zero : _since.elapsed;
    return s.position + late * s.rate;
  }

  Future<void> _heard() async {
    if (_reading) return;
    final playing = c.player.state.playing;
    var at = _down ?? _now;
    _down = null;
    if (playing) {
      at -= SubtitleMatch.reaction * c.player.state.rate;
      _held = true;
      widget.onHold(true);
      final paused = c.player.pause();
      widget.lines == null ? await paused : unawaited(paused);
    }
    var lines = widget.lines;
    if (lines == null) {
      if (!mounted) return;
      setState(() {
        _reading = true;
        _problem = null;
      });
      try {
        lines = await c.subtitleLines();
      } finally {
        if (mounted) setState(() => _reading = false);
      }
      if (!mounted) return;
      if (lines.isEmpty) {
        setState(() => _problem = 'Chưa có câu nào quanh đây. Xem thêm một đoạn rồi thử lại.');
        return _again();
      }
    }
    final (scale, delay) = await c.subtitleTiming();
    if (!mounted) return;
    setState(() => _match = SubtitleMatch(lines: lines!, heardAt: at.isNegative ? Duration.zero : at, scale: scale, delay: delay));
  }

  void _again() {
    setState(() => _match = null);
    if (!_held) return;
    _held = false;
    widget.onHold(false);
    unawaited(c.player.play());
  }

  @override
  Widget build(BuildContext context) => SafeArea(child: _match == null ? _listen() : _pick(_match!));

  Widget _listen() {
    final text = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Khớp theo câu đang nghe', style: text.titleMedium),
          const SizedBox(height: 4),
          Text('Nhân vật vừa bắt đầu nói một câu thì bấm ngay. Phim tạm dừng để bạn chọn câu đó trong phụ đề.', style: text.bodyMedium),
          if (_problem case final problem?) ...[const SizedBox(height: 4), Text(problem, style: text.bodyMedium)],
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              Listener(
                onPointerDown: (_) => _down = _now,
                onPointerCancel: (_) => _down = null,
                // let go elsewhere; a press is handled first
                onPointerUp: (_) => Timer.run(() => _down = null),
                child: FilledButton.icon(
                  autofocus: true,
                  onPressed: _heard,
                  icon: const Icon(IconsaxPlusLinear.volume_high, size: 18),
                  label: const Text('Vừa nghe một câu'),
                ),
              ),
              TextButton.icon(
                onPressed: () => c.seekRelative(const Duration(seconds: -5)),
                icon: const Icon(IconsaxPlusLinear.backward_5_seconds, size: 18),
                label: const Text('Nghe lại 5 giây'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _pick(SubtitleMatch m) {
    final text = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    final height = MediaQuery.textScalerOf(context).scale(52).clamp(52.0, 104.0);
    final near = m.nearest;
    return SizedBox(
      height: MediaQuery.sizeOf(context).height * 0.85,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 12, 4),
            child: Row(
              children: [
                Expanded(child: Text('Bạn vừa nghe câu nào?', style: text.titleMedium)),
                TextButton(onPressed: _again, child: const Text('Nghe câu khác')),
              ],
            ),
          ),
          Expanded(
            child: LayoutBuilder(
              builder: (context, box) {
                final all = m.lines.length * height;
                final middle = (near + 0.5) * height - box.maxHeight / 2;
                return Material(
                  type: MaterialType.transparency,
                  child: _LineList(
                    offset: middle.clamp(0.0, all > box.maxHeight ? all - box.maxHeight : 0.0),
                    height: height,
                    count: m.lines.length,
                    line: (i) => ListTile(
                      autofocus: i == near,
                      selected: i == near,
                      selectedTileColor: scheme.primaryContainer.withValues(alpha: 0.5),
                      dense: true,
                      leading: SizedBox(
                        width: 56,
                        child: Text(formatDuration(m.lines[i].start * m.scale + m.delay), style: text.bodySmall),
                      ),
                      title: Text(m.lines[i].text, maxLines: 2, overflow: TextOverflow.ellipsis, style: text.bodyMedium),
                      trailing: Text(formatShift(m.changeFor(m.lines[i])), style: text.bodySmall),
                      onTap: () => Navigator.pop(context, (m.heardAt, m.delayFor(m.lines[i]))),
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

/// Opens scrolled to [offset].
class _LineList extends StatefulWidget {
  const _LineList({required this.offset, required this.height, required this.count, required this.line});
  final double offset, height;
  final int count;
  final Widget Function(int) line;

  @override
  State<_LineList> createState() => _LineListState();
}

class _LineListState extends State<_LineList> {
  late final _scroll = ScrollController(initialScrollOffset: widget.offset);

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListView.builder(
    controller: _scroll,
    itemExtent: widget.height,
    itemCount: widget.count,
    itemBuilder: (context, i) => widget.line(i),
  );
}
