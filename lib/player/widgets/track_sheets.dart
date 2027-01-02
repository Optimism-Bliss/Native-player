import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:iconsax_plus/iconsax_plus.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';

import '../../bridge.dart';
import '../../util/format.dart';
import '../pip.dart';
import '../playback_controller.dart';
import '../player_host.dart';
import '../real_tracks.dart';
import 'subtitle_match_sheet.dart';
import 'subtitle_style_sheet.dart';

String audioTrackLabel(AudioTrack t) {
  if (t.id == 'auto') return 'Tự động';
  if (t.id == 'no') return 'Tắt';
  final parts = <String>[
    if (languageName(t.language).isNotEmpty) languageName(t.language),
    if ((t.title ?? '').isNotEmpty) t.title!,
    codecLabel(t.codec),
    channelLabel(t.audiochannels ?? t.channelscount),
  ].where((s) => s.isNotEmpty).toList();
  return parts.isEmpty ? 'Audio ${t.id}' : parts.join(' · ');
}

String subtitleTrackLabel(SubtitleTrack t) {
  if (t.id == 'auto') return 'Tự động';
  if (t.id == 'no') return 'Tắt';
  final parts = <String>[
    if (languageName(t.language).isNotEmpty) languageName(t.language),
    if ((t.title ?? '').isNotEmpty) t.title!,
    if (!t.uri) codecLabel(t.codec),
  ].where((s) => s.isNotEmpty).toList();
  return parts.isEmpty ? 'Phụ đề ${t.id}' : parts.join(' · ');
}

/// Short label for the chip buttons in the control bar.
String shortTrackLabel(String? language, String fallback) {
  final name = languageName(language);
  return name.isNotEmpty ? name : fallback;
}

Future<void> showAudioSheet(BuildContext context, Player player, ValueListenable<ActiveTracks> active,
    {void Function(AudioTrack)? onPick}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (context) => ValueListenableBuilder<ActiveTracks>(
      valueListenable: active,
      builder: (context, act, _) {
        final selected = act.audio;
        final tracks = player.state.tracks.realAudio;
        return _SheetList(
          title: 'Âm thanh',
          icon: IconsaxPlusLinear.audio_square,
          children: [
            if (tracks.isEmpty) const ListTile(title: Text('File không có track âm thanh')),
            for (final t in tracks)
              _TrackTile(
                label: audioTrackLabel(t),
                selected: t.id == selected,
                badge: t.isDefault == true ? 'Mặc định' : null,
                onTap: () {
                  player.setAudioTrack(t);
                  onPick?.call(t);
                  Navigator.pop(context);
                },
              ),
          ],
        );
      },
    ),
  );
}

const _sourceNames = {'addon': 'Addon', 'aiostreams': 'AIOStreams', 'upload': 'Tải lên', 'online': 'Đã chọn trước'};

String serverSubtitleLabel(ServerSubtitle s) {
  final lang = languageName(s.language);
  return [if (lang.isNotEmpty) lang, s.label].join(' · ');
}

/// Subtitle picker with source chips (like switching providers in the web
/// player): embedded tracks, server subtitles (AIOStreams and other addons,
/// uploads) and online search results (OpenSubtitles, SubDL…).
Future<void> showSubtitleSheet(BuildContext context, PlaybackController c) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (context) => _SubtitleSheet(c: c),
  );
}

class _SubtitleSheet extends StatefulWidget {
  const _SubtitleSheet({required this.c});
  final PlaybackController c;

  @override
  State<_SubtitleSheet> createState() => _SubtitleSheetState();
}

class _SubtitleSheetState extends State<_SubtitleSheet> {
  static const _all = '\u0000all';
  static const _file = '\u0000file';
  String _filter = _all;

  PlaybackController get c => widget.c;

  String _sourceOf(ServerSubtitle s) => _sourceNames[s.source] ?? s.source ?? 'Server';

  static const _subtitleExtensions = {'srt', 'ass', 'ssa', 'vtt', 'sub', 'txt'};

  /// Subtitle file from the device (Downloads, a USB drive…).
  Future<void> _pickLocal() async {
    try {
      final files = await Pip.hold(() => FilePicker.pickFiles(dialogTitle: 'Chọn file phụ đề'));
      if (files.isEmpty) return;
      final f = files.first;
      final ext = f.name.contains('.') ? f.name.split('.').last.toLowerCase() : '';
      if (!_subtitleExtensions.contains(ext)) {
        c.say('Chỉ hỗ trợ file .srt, .ass, .ssa, .vtt');
        return;
      }
      final bytes = await f.readAsBytes();
      if (bytes.isEmpty || bytes.length > 8 * 1024 * 1024) {
        c.say('File phụ đề rỗng hoặc quá lớn');
        return;
      }
      if (mounted) setState(() => _filter = _all);
      await c.loadLocalSubtitle(f.name, bytes);
    } catch (e) {
      c.say('Không mở được file: $e');
    }
  }

  Future<void> _search() async {
    final picked = await showDialog<String>(
      context: context,
      builder: (context) => _LanguagePicker(defaults: c.subtitleLanguages),
    );
    if (picked == null || picked.isEmpty) return;
    if (mounted) setState(() => _filter = _all);
    await c.searchOnline(picked);
  }

  @override
  Widget build(BuildContext context) {
    final player = c.player;
    final text = Theme.of(context).textTheme;
    return ListenableBuilder(
      listenable: Listenable.merge([c.active, c.serverSubtitles, c.serverSubtitleId, c.search, c.localSubtitles]),
      builder: (context, _) {
        final selected = c.active.value.subtitle;
        final serverOn = c.serverSubtitleId.value != null && selected == c.serverSubtitleTrackId;
        final embedded = player.state.tracks.realSubtitles.where((t) => !c.isServerTrack(t.id)).toList();
        final search = c.search.value;
        final server = [
          ...c.localSubtitles.value,
          ...c.serverSubtitles.value,
          ...search.results.where((r) => !c.serverSubtitles.value.any((s) => s.id == r.id)),
        ];
        final sources = <String>{for (final s in server) _sourceOf(s)}.toList();
        bool show(String source) => _filter == _all || _filter == source;

        Widget chip(String label, String value) => Padding(
          padding: const EdgeInsets.only(right: 6),
          child: ChoiceChip(
            label: Text(label),
            selected: _filter == value,
            visualDensity: VisualDensity.compact,
            onSelected: (_) => setState(() => _filter = value),
          ),
        );

        return _SheetList(
          title: 'Phụ đề',
          icon: IconsaxPlusLinear.subtitle,
          children: [
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: Row(
                children: [
                  chip('Tất cả', _all),
                  if (embedded.isNotEmpty) chip('Trong file', _file),
                  for (final src in sources) chip(src, src),
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: ActionChip(
                      avatar: const Icon(IconsaxPlusLinear.folder_open, size: 16),
                      label: const Text('Từ máy'),
                      visualDensity: VisualDensity.compact,
                      onPressed: _pickLocal,
                    ),
                  ),
                  ActionChip(
                    avatar: const Icon(IconsaxPlusLinear.search_normal_1, size: 16),
                    label: Text(search.done ? 'Tìm lại' : 'Tìm online'),
                    visualDensity: VisualDensity.compact,
                    onPressed: search.loading ? null : _search,
                  ),
                  Padding(
                    padding: const EdgeInsets.only(left: 6),
                    child: ActionChip(
                      avatar: const Icon(IconsaxPlusLinear.text, size: 16),
                      label: const Text('Kiểu chữ'),
                      visualDensity: VisualDensity.compact,
                      onPressed: () => showSubtitleStyleSheet(context, c.player),
                    ),
                  ),
                ],
              ),
            ),
            if (search.loading)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
                child: Row(
                  children: [
                    const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
                    const SizedBox(width: 10),
                    Text('Đang tìm phụ đề (${search.languages})…', style: text.bodySmall),
                  ],
                ),
              )
            else if (search.done && (search.note.isNotEmpty || search.results.isEmpty))
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
                child: Text(
                  search.results.isEmpty && search.note.isEmpty ? 'Không tìm thấy phụ đề online.' : search.note,
                  style: text.bodySmall,
                ),
              ),
            const SizedBox(height: 4),
            _TrackTile(
              label: 'Tắt',
              selected: selected == 'no',
              onTap: () {
                Navigator.pop(context);
                c.subtitlesOff();
                c.rememberSubtitleOff();
              },
            ),
            if (_filter == _all || _filter == _file)
              for (final t in embedded)
                _TrackTile(
                  label: subtitleTrackLabel(t),
                  selected: t.id == selected,
                  badge: t.uri ? 'Link' : 'Trong file',
                  onTap: () {
                    Navigator.pop(context);
                    c.rememberEmbeddedSubtitle(t);
                    c.selectEmbeddedSubtitle(t);
                  },
                ),
            for (final s in server)
              if (show(_sourceOf(s)))
                _TrackTile(
                  label: [
                    serverSubtitleLabel(s),
                    if (s.exactMatch) '✓ đúng bản',
                    if (s.downloads != null) '${s.downloads} lượt tải',
                  ].join(' · '),
                  selected: serverOn && c.serverSubtitleId.value == s.id,
                  badge: s.blocked ? '${_sourceOf(s)} · hết lượt' : _sourceOf(s),
                  onTap: s.blocked
                      ? () {}
                      : () {
                          Navigator.pop(context);
                          if (s.id.startsWith('device:')) {
                            c.selectLocalSubtitle(s);
                          } else {
                            c.rememberServerSubtitle(s);
                            c.selectServerSubtitle(s);
                          }
                        },
                ),
            const Divider(height: 12),
            _SubtitleTuning(c: c),
            _TranslateRow(c: c),
            _SyncRow(c: c),
            if (c.canMatchSubtitle)
              ListTile(
                dense: true,
                leading: const Icon(IconsaxPlusLinear.volume_high),
                title: const Text('Khớp theo câu đang nghe'),
                subtitle: const Text('Nghe một câu rồi chọn câu đó trong phụ đề'),
                onTap: () {
                  final nav = Navigator.of(context);
                  nav.pop();
                  showSubtitleMatchSheet(nav.context, c);
                },
              ),
            _SubtitleExtras(c: c, tracks: embedded),
          ],
        );
      },
    );
  }
}

/// Languages to search, defaulting to the server's subtitle languages.
class _LanguagePicker extends StatefulWidget {
  const _LanguagePicker({required this.defaults});
  final List<String> defaults;

  @override
  State<_LanguagePicker> createState() => _LanguagePickerState();
}

class _LanguagePickerState extends State<_LanguagePicker> {
  static const _common = ['vi', 'en', 'ja', 'ko', 'zh', 'th', 'fr', 'es', 'de'];
  late final Set<String> _picked = {...widget.defaults};

  @override
  Widget build(BuildContext context) {
    final all = {...widget.defaults, ..._common}.toList();
    return AlertDialog(
      title: const Text('Tìm phụ đề online'),
      content: Wrap(
        spacing: 6,
        runSpacing: 6,
        children: [
          for (final l in all)
            FilterChip(
              label: Text(languageName(l).isEmpty ? l : languageName(l)),
              selected: _picked.contains(l),
              onSelected: (on) => setState(() => on ? _picked.add(l) : _picked.remove(l)),
            ),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Huỷ')),
        FilledButton(
          onPressed: _picked.isEmpty ? null : () => Navigator.pop(context, all.where(_picked.contains).join(',')),
          child: const Text('Tìm'),
        ),
      ],
    );
  }
}

class _SheetList extends StatelessWidget {
  const _SheetList({required this.title, required this.icon, required this.children});
  final String title;
  final IconData icon;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.75),
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
              child: Row(
                children: [
                  Icon(icon),
                  const SizedBox(width: 12),
                  Text(title, style: Theme.of(context).textTheme.titleMedium),
                ],
              ),
            ),
            ...children,
          ],
        ),
      ),
    );
  }
}

class _TrackTile extends StatelessWidget {
  const _TrackTile({required this.label, required this.selected, required this.onTap, this.badge});
  final String label;
  final bool selected;
  final VoidCallback onTap;
  final String? badge;

  static final _shape = RoundedRectangleBorder(borderRadius: BorderRadius.circular(10));

  /// Looks like a dense, compact [ListTile] to the pixel, for two thirds of the work: a subtitle sheet opens with twenty.
  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final row = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: Row(
        children: [
          Icon(
            selected ? IconsaxPlusBold.tick_circle : IconsaxPlusLinear.record,
            size: 20,
            color: selected ? scheme.primary : scheme.onSurfaceVariant,
          ),
          const SizedBox(width: 12),
          // Long addon labels (full release names) stay on one line.
          Expanded(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: text.bodyMedium)),
          if (badge != null)
            Container(
              margin: const EdgeInsets.only(left: 12),
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: scheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(6),
              ),
              child: Text(badge!, style: text.labelSmall),
            ),
        ],
      ),
    );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 1),
      child: Semantics(
        button: true,
        child: InkWell(
          customBorder: _shape,
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 40),
            child: selected
                ? Ink(
                    decoration: ShapeDecoration(shape: _shape, color: scheme.primaryContainer.withValues(alpha: 0.6)),
                    child: row,
                  )
                : row,
          ),
        ),
      ),
    );
  }
}

/// Subtitle delay and size. With mpv they also work for libass-rendered ASS tracks.
class _SubtitleTuning extends StatefulWidget {
  const _SubtitleTuning({required this.c});
  final PlaybackController c;

  @override
  State<_SubtitleTuning> createState() => _SubtitleTuningState();
}

class _SubtitleTuningState extends State<_SubtitleTuning> {
  double _delay = 0;
  double _scale = 1;

  @override
  void initState() {
    super.initState();
    () async {
      final [delay, scale] = await widget.c.player.props(['sub-delay', 'sub-scale']);
      final d = double.tryParse(delay) ?? 0;
      final s = double.tryParse(scale) ?? 1;
      if (mounted) {
        setState(() {
          _delay = d;
          _scale = s;
        });
      }
    }();
  }

  /// Thanh kéo ±10 s; số nhập tay được tới ±10 phút.
  static const _sliderMax = 10.0;

  Future<void> _setDelay(double v) async {
    setState(() => _delay = double.parse(v.clamp(-600.0, 600.0).toStringAsFixed(1)));
    await widget.c.setSubtitleDelay(_delay);
  }

  /// Nhập số giây (âm = phụ đề hiện sớm hơn), chấp nhận dấu phẩy.
  Future<void> _typeDelay() async {
    final ctl = TextEditingController(text: _delay.toStringAsFixed(1));
    final v = await showDialog<double>(
      context: context,
      builder: (ctx) {
        void submit() {
          final x = double.tryParse(ctl.text.trim().replaceAll(',', '.').replaceAll('+', '').replaceAll('−', '-'));
          if (x != null) Navigator.of(ctx).pop(x);
        }

        return AlertDialog(
          title: const Text('Độ trễ phụ đề'),
          content: TextField(
            controller: ctl,
            autofocus: true,
            keyboardType: const TextInputType.numberWithOptions(signed: true, decimal: true),
            decoration: const InputDecoration(
              suffixText: 'giây',
              helperText: 'Số dương: phụ đề hiện muộn hơn. Số âm: sớm hơn.',
            ),
            onSubmitted: (_) => submit(),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('Huỷ')),
            FilledButton(onPressed: submit, child: const Text('Đặt')),
          ],
        );
      },
    );
    ctl.dispose();
    if (v != null) await _setDelay(v);
  }

  Future<void> _setScale(double v) async {
    setState(() => _scale = v);
    await widget.c.player.setProps({'sub-scale': v.toStringAsFixed(2)});
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    const compact = VisualDensity.compact;
    // Delay and size share one row on wide screens (landscape phones, desktop).
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: Wrap(
        spacing: 24,
        runSpacing: 4,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          if (!widget.c.player.canMoveSubtitle)
            Text(PlaybackController.cannotMove, style: text.bodySmall)
          else ...[
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('Độ trễ', style: text.bodyMedium),
                const SizedBox(width: 8),
                IconButton.filledTonal(
                  visualDensity: compact,
                  iconSize: 18,
                  onPressed: () => _setDelay(_delay - 0.1),
                  icon: const Icon(IconsaxPlusLinear.minus),
                ),
                // bấm vào số để nhập
                Tooltip(
                  message: 'Nhập số giây',
                  child: InkWell(
                    borderRadius: BorderRadius.circular(6),
                    onTap: _typeDelay,
                    child: SizedBox(
                      width: 72,
                      height: 36,
                      child: Center(
                        child: Text(
                          '${_delay >= 0 ? '+' : ''}${_delay.toStringAsFixed(1)} s',
                          textAlign: TextAlign.center,
                          style: text.bodyMedium?.copyWith(decoration: TextDecoration.underline),
                        ),
                      ),
                    ),
                  ),
                ),
                IconButton.filledTonal(
                  visualDensity: compact,
                  iconSize: 18,
                  onPressed: () => _setDelay(_delay + 0.1),
                  icon: const Icon(IconsaxPlusLinear.add),
                ),
                IconButton(
                  visualDensity: compact,
                  iconSize: 18,
                  onPressed: () => _setDelay(0),
                  tooltip: 'Đặt lại',
                  icon: const Icon(IconsaxPlusLinear.refresh),
                ),
              ],
            ),
            SizedBox(
              width: 280,
              child: Slider(
                value: _delay.clamp(-_sliderMax, _sliderMax),
                min: -_sliderMax,
                max: _sliderMax,
                divisions: 200,
                label: '${_delay >= 0 ? '+' : ''}${_delay.toStringAsFixed(1)} s',
                onChanged: _setDelay,
              ),
            ),
          ],
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('Cỡ chữ', style: text.bodyMedium),
              SizedBox(
                width: 180,
                child: Slider(
                  value: _scale,
                  min: 0.5,
                  max: 2.0,
                  divisions: 15,
                  label: '${(_scale * 100).round()}%',
                  onChanged: _setScale,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

Future<void> showPlaybackInfo(BuildContext context, Player player, ActiveTracks active) async {
  final [hwdec, vo, container, drops, decoderDrops, rate, cached] = await player.props([
    'hwdec-current', 'current-vo', 'file-format', 'frame-drop-count', 'decoder-frame-drop-count', 'estimated-vf-fps', 'demuxer-cache-duration', //
  ]);
  final fps = double.tryParse(rate), cache = double.tryParse(cached);
  if (!context.mounted) return;
  final v = player.state.videoParams;
  final tracks = player.state.tracks;
  final videoTrack = active.videoOf(tracks);
  final audioTrack = active.audioOf(tracks);
  final subTrack = active.subtitleOf(tracks);
  final rows = <(String, String)>[
    ('Container', container),
    (
      'Video',
      [
        codecLabel(videoTrack?.codec),
        resolutionLabel(v.w, v.h),
        if (v.w != null) '${v.w}×${v.h}',
      ].where((s) => s.isNotEmpty).join(' · '),
    ),
    ('Pixel format', [v.pixelformat, v.hwPixelformat].whereType<String>().where((s) => s.isNotEmpty).join(' / ')),
    ('Màu', [v.primaries, v.gamma, v.colormatrix].whereType<String>().join(' · ')),
    ('Tín hiệu HDR', hdrLabel(v.primaries, v.gamma).isEmpty ? 'SDR' : hdrLabel(v.primaries, v.gamma)),
    ('Giải mã phần cứng', hwdec.isEmpty || hwdec == 'no' ? 'Không (giải mã mềm)' : hwdec),
    ('Video output', vo),
    (
      'Khung hình',
      [
        if (fps != null) '${fps.toStringAsFixed(1)} fps',
        'rơi ${drops.isEmpty ? '0' : drops} (hiển thị) / ${decoderDrops.isEmpty ? '0' : decoderDrops} (giải mã)',
      ].join(' · '),
    ),
    ('Bộ đệm', cache == null ? '' : '${cache.toStringAsFixed(0)} giây'),
    ('Âm thanh', audioTrack == null ? 'Không có' : audioTrackLabel(audioTrack)),
    ('Phụ đề', subTrack == null ? 'Tắt' : subtitleTrackLabel(subTrack)),
  ];
  await showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      icon: const Icon(IconsaxPlusLinear.info_circle),
      title: const Text('Thông tin phát'),
      // Scrollable: in landscape on phones the dialog is taller than the screen.
      scrollable: true,
      content: SizedBox(
        width: 460,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final (k, val) in rows)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(width: 170, child: Text(k, style: Theme.of(context).textTheme.labelLarge)),
                    const SizedBox(width: 8),
                    Expanded(child: SelectableText(val.isEmpty ? '—' : val)),
                  ],
                ),
              ),
            const SizedBox(height: 8),
            Text(
              'Tín hiệu HDR chỉ cho biết nguồn mang gì, không có nghĩa màn hình đang xuất HDR.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ),
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Đóng'))],
    ),
  );
}


/// Manual subtitle height and the bilingual (second line) track.
class _SubtitleExtras extends StatelessWidget {
  const _SubtitleExtras({required this.c, required this.tracks});
  final PlaybackController c;
  final List<SubtitleTrack> tracks;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    const compact = VisualDensity.compact;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
      child: Wrap(
        spacing: 24,
        runSpacing: 4,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          ValueListenableBuilder<int>(
            valueListenable: PlaybackController.subOffset,
            builder: (context, off, _) => Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('Vị trí', style: text.bodyMedium),
                const SizedBox(width: 8),
                IconButton.filledTonal(
                  visualDensity: compact,
                  iconSize: 18,
                  tooltip: 'Hạ xuống (Shift+R)',
                  onPressed: () => c.moveSubtitles(-2),
                  icon: const Icon(IconsaxPlusLinear.arrow_down_1),
                ),
                SizedBox(width: 48, child: Text('${off >= 0 ? '+' : ''}$off', textAlign: TextAlign.center)),
                IconButton.filledTonal(
                  visualDensity: compact,
                  iconSize: 18,
                  tooltip: 'Nâng lên (R)',
                  onPressed: () => c.moveSubtitles(2),
                  icon: const Icon(IconsaxPlusLinear.arrow_up_2),
                ),
              ],
            ),
          ),
          if (tracks.isNotEmpty)
            ValueListenableBuilder<String>(
              valueListenable: c.secondarySubtitle,
              builder: (context, sec, _) => Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('Song ngữ', style: text.bodyMedium),
                  const SizedBox(width: 8),
                  DropdownButton<String>(
                    value: tracks.any((t) => t.id == sec) ? sec : 'no',
                    isDense: true,
                    onChanged: (v) => c.setSecondarySubtitle(v ?? 'no'),
                    items: [
                      const DropdownMenuItem(value: 'no', child: Text('Tắt')),
                      for (final t in tracks) DropdownMenuItem(value: t.id, child: Text(subtitleTrackLabel(t))),
                    ],
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// "Dịch phụ đề (AI)": shown when the server allows it. Translates the server / device subtitle on screen,
/// the part being watched first, and keeps adding lines while playing.
class _TranslateRow extends StatelessWidget {
  const _TranslateRow({required this.c});
  final PlaybackController c;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([c.translator.target, c.translator.state, c.serverSubtitleId]),
      builder: (context, _) {
        final target = c.translator.target.value;
        if (target == null) return const SizedBox.shrink();
        final st = c.translator.state.value;
        final lang = languageName(target);
        final src = c.translatableSubtitle;
        String subtitle;
        Widget? trailing;
        if (st != null && st.error.isNotEmpty && st.done == 0) {
          subtitle = 'Lỗi: ${st.error}';
          trailing = TextButton(onPressed: c.translate, child: const Text('Thử lại'));
        } else if (st != null) {
          final pct = st.total > 0 ? (st.done * 100 / st.total).floor() : 0;
          subtitle = st.running && st.error.isNotEmpty
              ? 'Dịch được $pct%, đang chờ: ${st.error}'
              : st.running
              ? 'Dịch nền ${st.source.label} — $pct% (${st.done}/${st.total} câu), ưu tiên đoạn đang xem; tắt phim vẫn dịch tiếp'
              : st.error.isNotEmpty
                  ? 'Dịch được $pct%, tạm dừng: ${st.error}'
                  : st.saved
                      ? 'Đã dịch ${st.done}/${st.total} câu — đã lưu vào danh sách phụ đề'
                      : 'Đã dịch ${st.done}/${st.total} câu';
          // error (rate limit, bad key…): always offer a manual retry, even while the server keeps waiting
          trailing = st.error.isNotEmpty
              ? TextButton(onPressed: c.translate, child: const Text('Thử lại'))
              : st.running
                  ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                  : null;
        } else if (src != null) {
          subtitle = 'Dịch "${src.label}" sang $lang khi đang xem';
          trailing = FilledButton.tonal(onPressed: c.translate, child: const Text('Dịch'));
        } else {
          subtitle = 'Chọn một phụ đề của máy chủ hoặc trên máy trước (phụ đề nhúng trong file chưa dịch được)';
        }
        return ListTile(
          dense: true,
          leading: const Icon(IconsaxPlusLinear.translate),
          title: Text('Dịch phụ đề sang $lang (AI)'),
          subtitle: Text(subtitle, maxLines: 4, overflow: TextOverflow.ellipsis),
          trailing: trailing,
        );
      },
    );
  }
}

/// "Tự khớp thời gian": the server works out how far the subtitle on screen is off (subtitle shipped with the
/// release, else the film's audio) and the player shifts / stretches it (mpv sub-delay + sub-speed).
class _SyncRow extends StatelessWidget {
  const _SyncRow({required this.c});
  final PlaybackController c;

  static String _offset(Duration d) {
    final ms = d.inMilliseconds;
    return '${ms >= 0 ? '+' : '−'}${(ms.abs() / 1000).toStringAsFixed(1)} s';
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([c.timing.state, c.serverSubtitleId]),
      builder: (context, _) {
        final src = c.syncableSubtitle;
        final st = c.timing.state.value;
        if (src == null && st == null) return const SizedBox.shrink();
        String subtitle;
        Widget? trailing;
        if (st == null) {
          subtitle = 'Phụ đề nhanh / chậm so với lời thoại? Máy chủ so với phụ đề đi kèm bản phim hoặc nghe âm thanh để chỉnh';
          trailing = FilledButton.tonal(onPressed: c.fixTiming, child: const Text('Khớp'));
        } else if (st.state == 'running') {
          subtitle = st.step.isNotEmpty ? st.step : 'Đang khớp…';
          trailing = const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2));
        } else if (st.state == 'error') {
          subtitle = 'Lỗi: ${st.error}';
          trailing = TextButton(onPressed: c.fixTiming, child: const Text('Thử lại'));
        } else {
          final fps = (st.scale - 1).abs() > 1e-6 ? ' · tốc độ ×${st.scale.toStringAsFixed(4)}' : '';
          final how = st.method == 'audio' ? 'theo âm thanh phim' : st.note;
          subtitle = 'Đã chỉnh ${_offset(st.offset)}$fps ($how)${st.confident ? '' : ' — chưa chắc chắn'}';
          // reference result looks off: check against the audio instead
          trailing = TextButton(onPressed: () => c.fixTiming(audio: true), child: const Text('Theo âm thanh'));
        }
        return ListTile(
          dense: true,
          leading: const Icon(IconsaxPlusLinear.timer_1),
          title: const Text('Tự khớp thời gian phụ đề'),
          subtitle: Text(subtitle, maxLines: 2, overflow: TextOverflow.ellipsis),
          trailing: trailing,
        );
      },
    );
  }
}
