import 'dart:async';

import 'package:iconsax_plus/iconsax_plus.dart';
import 'package:material_ui/material_ui.dart';

import '../../util/format.dart';
import '../audio_tuning.dart';
import '../picture_session.dart';
import '../picture_tuning.dart';
import '../playback_controller.dart';
import '../player_settings.dart';
import '../skip_marks.dart';
import '../skip_session.dart';
import '../watch_guard.dart';

/// Sleep timer, opening / ending marks, picture and sound adjustments. [onLock]: touch screens.
Future<void> showMoreSheet(BuildContext context, PlaybackController c, SkipSession skip, {PictureSession? picture, VoidCallback? onLock}) => showModalBottomSheet<void>(
  context: context,
  isScrollControlled: true,
  builder: (context) => _MoreSheet(c: c, skip: skip, picture: picture, onLock: onLock),
);

class _MoreSheet extends StatefulWidget {
  const _MoreSheet({required this.c, required this.skip, this.picture, this.onLock});
  final PlaybackController c;
  final SkipSession skip;
  final PictureSession? picture;
  final VoidCallback? onLock;

  @override
  State<_MoreSheet> createState() => _MoreSheetState();
}

class _MoreSheetState extends State<_MoreSheet> {
  final _guard = WatchGuard.instance;
  PlaybackController get c => widget.c;
  SkipSession get skip => widget.skip;

  Widget _head(String t) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
    child: Text(t, style: Theme.of(context).textTheme.titleMedium),
  );

  Widget _chips(List<Widget> children) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 16),
    child: Wrap(spacing: 8, runSpacing: 8, children: children),
  );

  /// Colours on screen that are not on disk yet: a slider is being moved.
  bool _unsaved = false;

  @override
  void dispose() {
    if (widget.picture case final p? when _unsaved) unawaited(p.change(p.tuning));
    super.dispose();
  }

  Future<void> _mark(SkipMarks m, String done) async {
    await skip.mark(m);
    c.say(done);
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) => SafeArea(
    child: ConstrainedBox(
      constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.85),
      child: ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.only(bottom: 16),
        children: [
          if (widget.onLock != null)
            ListTile(
              leading: const Icon(IconsaxPlusLinear.lock_1),
              title: const Text('Khoá màn hình'),
              subtitle: const Text('Chạm nhầm không còn tác dụng'),
              onTap: () {
                Navigator.pop(context);
                widget.onLock!();
              },
            ),
          ..._sleep(),
          if (skip.canMark) ..._marks(),
          if (widget.picture case final p?) ..._picture(p),
          if (!c.isMedia3) ..._sound(),
        ],
      ),
    ),
  );

  List<Widget> _sleep() {
    final at = _guard.sleepAt.value;
    return [
      _head(at == null ? 'Hẹn giờ tắt' : 'Hẹn giờ tắt · dừng lúc ${formatClock(at)}'),
      _chips([
        ChoiceChip(
          label: const Text('Không hẹn'),
          selected: at == null && !_guard.sleepAtEnd.value,
          onSelected: (_) => setState(() => _guard.sleepIn(null)),
        ),
        for (final m in const [15, 30, 45, 60, 90])
          ChoiceChip(
            label: Text('$m phút'),
            selected: false,
            onSelected: (_) {
              _guard.sleepIn(Duration(minutes: m));
              c.say('Phim sẽ dừng sau $m phút');
              Navigator.pop(context);
            },
          ),
        ChoiceChip(
          label: const Text('Hết phim / tập này'),
          selected: _guard.sleepAtEnd.value,
          onSelected: (_) => setState(_guard.sleepAfterEpisode),
        ),
      ]),
    ];
  }

  List<Widget> _marks() {
    final m = skip.marks;
    final now = c.player.state.position, total = c.player.state.duration;
    final known = [
      if (m.introEnd != null) 'mở đầu tới ${formatDuration(m.introEnd!)}',
      if (m.outroLeft != null) 'kết phim ${formatDuration(m.outroLeft!)} cuối',
    ].join(' · ');
    final given = [
      for (final s in skip.community)
        switch (s.kind) {
          SkipKind.recap => 'tóm tắt tới ${formatDuration(s.end)}',
          SkipKind.intro => 'mở đầu ${formatDuration(s.start)}–${formatDuration(s.end)}',
          SkipKind.outro => 'kết phim từ ${formatDuration(s.start)}',
        },
    ].join(' · ');
    final early = now >= const Duration(seconds: 5) && now <= const Duration(minutes: 15) && now < total;
    final late = total > Duration.zero && now > total * 0.5 && now < total;
    return [
      _head('Bỏ qua mở đầu / kết phim'),
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
        child: Text(
          known.isNotEmpty
              ? 'Đã đánh dấu cho cả bộ: $known'
              : given.isNotEmpty
              ? 'Mốc có sẵn của tập này (TheIntroDB): $given. Không đúng thì đánh dấu lại ở đây, dùng cho cả bộ.'
              : 'Chưa có mốc cho tập này. Đánh dấu một lần ở đây để dùng cho mọi tập của bộ, trên mọi thiết bị.',
        ),
      ),
      _chips([
        ActionChip(
          label: const Text('Mở đầu bắt đầu ở đây'),
          onPressed: !early
              ? null
              : () => _mark(SkipMarks(introStart: now, introEnd: (m.introEnd ?? Duration.zero) > now ? m.introEnd : null, outroLeft: m.outroLeft), 'Mở đầu từ ${formatDuration(now)}'),
        ),
        ActionChip(
          label: const Text('Mở đầu hết ở đây'),
          onPressed: !early
              ? null
              : () => _mark(SkipMarks(introStart: (m.introStart ?? now) < now ? m.introStart : null, introEnd: now, outroLeft: m.outroLeft), 'Mở đầu tới ${formatDuration(now)}, dùng cho cả bộ'),
        ),
        ActionChip(
          label: const Text('Kết phim bắt đầu ở đây'),
          onPressed: !late
              ? null
              : () => _mark(SkipMarks(introStart: m.introStart, introEnd: m.introEnd, outroLeft: total - now), 'Đã đánh dấu kết phim cho cả bộ'),
        ),
        if (known.isNotEmpty) ActionChip(label: const Text('Xoá mốc'), onPressed: () => _mark(const SkipMarks(), 'Đã xoá mốc của bộ này')),
      ]),
    ];
  }

  List<Widget> _picture(PictureSession p) {
    final t = p.tuning;
    void set(PictureTuning next, {bool keep = true}) {
      _unsaved = !keep;
      unawaited(p.change(next, keep: keep));
      setState(() {});
    }

    Widget slider(String label, int value, PictureTuning Function(int) next) => Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Row(
        children: [
          SizedBox(width: 96, child: Text(label)),
          Expanded(
            child: Slider(
              value: value.toDouble(),
              min: -PictureTuning.range.toDouble(),
              max: PictureTuning.range.toDouble(),
              divisions: PictureTuning.range,
              onChanged: (v) => set(next(v.round()), keep: false),
              onChangeEnd: (v) => set(next(v.round())),
            ),
          ),
          SizedBox(width: 40, child: Text('${value > 0 ? '+' : ''}$value', textAlign: TextAlign.end)),
        ],
      ),
    );

    return [
      _head((skip.c.request.group ?? '').isNotEmpty ? 'Hình ảnh · nhớ riêng cho bộ này' : 'Hình ảnh · nhớ riêng cho phim này'),
      if (PictureSession.canSharpen) ...[
        _chips([
          for (final v in Sharpen.values)
            ChoiceChip(label: Text(v == Sharpen.off ? 'Không làm nét' : v.label), selected: p.sharpen == v, onSelected: (_) => set(t.withSharpen(v))),
        ]),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
          child: Text('Hoạt hình: chỉ tác dụng với phim SDR từ Full HD trở xuống. Bị giật thì chọn mức nhẹ hơn.', style: Theme.of(context).textTheme.bodySmall),
        ),
      ],
      if (PictureSession.coloursCostPip)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: Text('Phim đã chỉnh màu không thu vào cửa sổ nhỏ khi rời app.', style: Theme.of(context).textTheme.bodySmall),
        ),
      slider('Độ sáng', t.brightness, (v) => t.withColour(brightness: v)),
      slider('Tương phản', t.contrast, (v) => t.withColour(contrast: v)),
      slider('Độ đậm màu', t.saturation, (v) => t.withColour(saturation: v)),
      if (!t.isDefault) _chips([ActionChip(label: const Text('Về mặc định'), onPressed: () => set(const PictureTuning()))]),
    ];
  }

  List<Widget> _sound() {
    final delay = c.audioDelay.value;
    return [
      _head('Âm thanh'),
      SwitchListTile(
        secondary: const Icon(IconsaxPlusLinear.volume_high),
        title: const Text('Rõ lời thoại'),
        subtitle: const Text('Giảm tiếng trầm, nâng giọng nói'),
        value: PlayerSettings.clearVoice,
        onChanged: (v) async {
          setState(() => PlayerSettings.clearVoice = v);
          if (!await c.applyAudioFilters()) {
            PlayerSettings.clearVoice = false;
            c.say('Máy này không dùng được "Rõ lời thoại"');
            if (mounted) setState(() {});
          }
          unawaited(PlayerSettings.save());
        },
      ),
      ListTile(
        title: Text('Lệch tiếng: ${delay.inMilliseconds > 0 ? '+' : ''}${delay.inMilliseconds} ms'),
        subtitle: const Text('Tiếng chậm hơn hình (tai nghe Bluetooth): bấm −. Chỉ áp dụng cho lần xem này.'),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final (label, ms) in const [('−', -50), ('+', 50)])
              IconButton(
                onPressed: () async {
                  await c.setAudioDelay(AudioTuning.clampDelay(delay + Duration(milliseconds: ms)));
                  if (mounted) setState(() {});
                },
                icon: Text(label, style: Theme.of(context).textTheme.titleLarge),
              ),
          ],
        ),
      ),
    ];
  }
}
