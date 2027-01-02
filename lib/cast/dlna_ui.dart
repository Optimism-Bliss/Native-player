/// "Phát lên TV (DLNA)": pick a TV on the home network, then a remote for it.
library;

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:iconsax_plus/iconsax_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../util/format.dart';
import '../util/snack.dart';
import 'dlna/device.dart';
import 'dlna/session.dart';
import 'dlna/ssdp.dart';

const _lastKey = 'dlna_last_udn';

/// Bottom sheet listing the TVs found; the last used one first. Null when cancelled.
Future<DlnaRenderer?> pickDlnaRenderer(BuildContext context) {
  return showModalBottomSheet<DlnaRenderer>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (_) => const _Picker(),
  );
}

class _Picker extends StatefulWidget {
  const _Picker();
  @override
  State<_Picker> createState() => _PickerState();
}

class _PickerState extends State<_Picker> {
  List<DlnaRenderer>? _found;
  String? _last;

  @override
  void initState() {
    super.initState();
    unawaited(_scan());
  }

  Future<void> _scan() async {
    setState(() => _found = null);
    final p = await SharedPreferences.getInstance();
    _last = p.getString(_lastKey);
    final list = await discoverRenderers();
    list.sort((a, b) => (b.udn == _last ? 1 : 0) - (a.udn == _last ? 1 : 0));
    if (mounted) setState(() => _found = list);
  }

  @override
  Widget build(BuildContext context) {
    final found = _found;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 0, 8, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ListTile(
              title: Text('Phát lên TV (DLNA)', style: Theme.of(context).textTheme.titleMedium),
              subtitle: const Text('TV LG, Samsung, Sony, TCL… cùng Wi-Fi với máy này. Không cần cài gì lên TV.'),
              trailing: IconButton(
                tooltip: 'Tìm lại',
                onPressed: found == null ? null : _scan,
                icon: const Icon(IconsaxPlusLinear.refresh),
              ),
            ),
            if (found == null)
              const Padding(
                padding: EdgeInsets.all(24),
                child: Center(child: CircularProgressIndicator()),
              )
            else if (found.isEmpty)
              const Padding(
                padding: EdgeInsets.fromLTRB(16, 8, 16, 16),
                child: Text(
                  'Không thấy TV nào. Kiểm tra: TV đang bật và cùng Wi-Fi; trên TV bật chia sẻ / DLNA '
                  '(Samsung: Kết nối thiết bị ngoài → Truy cập thiết bị; LG: Cài đặt → Kết nối → '
                  'Chia sẻ màn hình / LG Connect Apps); Wi-Fi khách / chặn thiết bị cùng mạng sẽ làm TV không thấy nhau.',
                ),
              )
            else
              for (final r in found)
                ListTile(
                  leading: const Icon(IconsaxPlusLinear.monitor),
                  title: Text(r.name),
                  subtitle: Text([r.manufacturer, r.model, r.host].where((s) => s.isNotEmpty).join(' · ')),
                  trailing: r.udn == _last ? const Text('Lần trước') : null,
                  onTap: () async {
                    final p = await SharedPreferences.getInstance();
                    await p.setString(_lastKey, r.udn);
                    if (context.mounted) Navigator.pop(context, r);
                  },
                ),
          ],
        ),
      ),
    );
  }
}

/// Remote for a running DLNA session. Closing it stops the TV (the relay needs the app anyway).
class DlnaRemoteScreen extends StatefulWidget {
  const DlnaRemoteScreen({super.key, required this.session});
  final DlnaSession session;

  static Future<void> open(BuildContext context, DlnaSession session) =>
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => DlnaRemoteScreen(session: session)));

  @override
  State<DlnaRemoteScreen> createState() => _DlnaRemoteScreenState();
}

class _DlnaRemoteScreenState extends State<DlnaRemoteScreen> {
  int? _volume;
  bool _muted = false;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    unawaited(_readVolume());
  }

  Future<void> _readVolume() async {
    try {
      final v = await widget.session.volume();
      final m = await widget.session.muted();
      if (mounted) {
        setState(() {
          _volume = v;
          _muted = m ?? false;
        });
      }
    } on Object {
      // TV không báo âm lượng
    }
  }

  /// Mọi nút: TV có thể bận / mất kết nối — báo lỗi thay vì văng.
  Future<void> _run(Future<void> Function() f) async {
    try {
      await f();
    } on Object catch (e) {
      if (mounted) showSnack(context, '$e'.replaceFirst('Exception: ', ''));
    }
  }

  Future<void> _stepVolume(int d) => _run(() async {
        final v = ((_volume ?? 20) + d).clamp(0, 100);
        await widget.session.setVolume(v);
        if (mounted) setState(() => _volume = v);
      });

  Future<void> _pickSubtitle() async {
    final s = widget.session;
    final cur = s.subtitle.value;
    final picked = await showModalBottomSheet<(DlnaSubtitle?,)>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (context) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            const ListTile(
              title: Text('Phụ đề trên TV'),
              subtitle: Text('Đổi phụ đề thì phim được mở lại trên TV đúng chỗ đang xem (mất vài giây). '
                  'Phụ đề có sẵn trong file MKV: chọn bằng remote của TV.'),
            ),
            ListTile(
              leading: Icon(cur == null ? IconsaxPlusBold.tick_circle : IconsaxPlusLinear.record),
              title: const Text('Tắt phụ đề'),
              onTap: () => Navigator.pop(context, (null,)),
            ),
            for (final x in s.media.subtitles)
              ListTile(
                leading: Icon(cur?.id == x.id ? IconsaxPlusBold.tick_circle : IconsaxPlusLinear.record),
                title: Text(x.label),
                onTap: () => Navigator.pop(context, (x,)),
              ),
          ],
        ),
      ),
    );
    if (picked == null || picked.$1?.id == cur?.id || !mounted) return;
    setState(() => _busy = true);
    await _run(() => s.setSubtitle(picked.$1));
    if (mounted) setState(() => _busy = false);
  }

  /// "Dừng phát trên TV" stops; leaving with ← keeps the TV playing (the session runs on in the background).
  bool _stop = false;

  @override
  void dispose() {
    final s = widget.session;
    if (_stop || s.status.value.error != null) {
      unawaited(s.close());
    } else if (!s.closed) {
      DlnaSession.active = s;
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.session;
    return Scaffold(
      appBar: AppBar(title: Text(s.renderer.name)),
      body: ValueListenableBuilder<DlnaStatus>(
        valueListenable: s.status,
        builder: (context, st, _) {
          final over = s.closed; // the TV is done with the film: nothing left to control
          return ListView(
            padding: const EdgeInsets.all(20),
            children: [
              Text(s.media.title, style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(height: 8),
              Text(over ? 'TV đã dừng phát phim này' : switch (st.state) {
                'PLAYING' => 'Đang phát trên TV',
                'PAUSED_PLAYBACK' => 'Tạm dừng',
                'TRANSITIONING' || '' => 'Đang mở trên TV…',
                'STOPPED' || 'NO_MEDIA_PRESENT' => 'Đã dừng',
                _ => st.state,
              }),
              if (over)
                const SizedBox.shrink()
              else if (st.path == DlnaPath.relay)
                const Padding(
                  padding: EdgeInsets.only(top: 8),
                  child: Text(
                    'TV đang nhận phim qua máy này (TV không mở được link của máy chủ): giữ máy cùng Wi-Fi tới khi xem xong.',
                    style: TextStyle(color: Colors.orange),
                  ),
                )
              else if (st.path == DlnaPath.direct)
                const Padding(
                  padding: EdgeInsets.only(top: 8),
                  child: Text('TV tự tải phim từ máy chủ — không cần điện thoại.', style: TextStyle(color: Colors.green)),
                ),
              if (st.error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(st.error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
                ),
              const SizedBox(height: 24),
              _TimeBar(
                key: const ValueKey('time'),
                position: st.position,
                duration: st.duration,
                onSeek: over ? null : (to) => _run(() => s.seekTo(to)),
              ),
              const SizedBox(height: 16),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  IconButton.filledTonal(
                    iconSize: 32,
                    onPressed: over ? null : () => _run(() => s.seekTo(st.position - const Duration(seconds: 10))),
                    icon: const Icon(IconsaxPlusLinear.backward_10_seconds),
                  ),
                  const SizedBox(width: 16),
                  IconButton.filled(
                    iconSize: 48,
                    onPressed: over ? null : () => _run(s.togglePause),
                    icon: Icon(st.playing ? IconsaxPlusBold.pause : IconsaxPlusBold.play),
                  ),
                  const SizedBox(width: 16),
                  IconButton.filledTonal(
                    iconSize: 32,
                    onPressed: over ? null : () => _run(() => s.seekTo(st.position + const Duration(seconds: 10))),
                    icon: const Icon(IconsaxPlusLinear.forward_10_seconds),
                  ),
                ],
              ),
              if (s.hasVolume && !over) ...[
                const SizedBox(height: 20),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    IconButton.filledTonal(
                      tooltip: 'Nhỏ hơn',
                      onPressed: () => _stepVolume(-2),
                      icon: const Icon(IconsaxPlusLinear.volume_low),
                    ),
                    const SizedBox(width: 8),
                    IconButton(
                      tooltip: _muted ? 'Bật tiếng' : 'Tắt tiếng',
                      onPressed: () => _run(() async {
                        await s.setMute(!_muted);
                        if (mounted) setState(() => _muted = !_muted);
                      }),
                      icon: Icon(_muted ? IconsaxPlusLinear.volume_slash : IconsaxPlusLinear.volume_high),
                    ),
                    SizedBox(
                      width: 56,
                      child: Text(_volume == null ? '—' : '$_volume', textAlign: TextAlign.center, style: Theme.of(context).textTheme.titleMedium),
                    ),
                    IconButton.filledTonal(
                      tooltip: 'To hơn',
                      onPressed: () => _stepVolume(2),
                      icon: const Icon(IconsaxPlusLinear.volume_high),
                    ),
                  ],
                ),
              ],
              const SizedBox(height: 12),
              ValueListenableBuilder<DlnaSubtitle?>(
                valueListenable: s.subtitle,
                builder: (context, sub, _) => OutlinedButton.icon(
                  onPressed: _busy || over ? null : _pickSubtitle,
                  icon: _busy
                      ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(IconsaxPlusLinear.subtitle),
                  label: Text(sub == null ? 'Phụ đề: tắt' : 'Phụ đề: ${sub.label}', overflow: TextOverflow.ellipsis),
                ),
              ),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                onPressed: () {
                  _stop = true;
                  Navigator.pop(context);
                },
                icon: Icon(over ? IconsaxPlusLinear.close_circle : IconsaxPlusLinear.stop),
                label: Text(over ? 'Đóng' : 'Dừng phát trên TV'),
              ),
              const SizedBox(height: 8),
              if (!over)
                Text(
                  st.path == DlnaPath.relay
                      ? 'Bấm ← để thoát: TV vẫn phát. Điện thoại có thể tắt màn hình hoặc dùng app khác, chỉ đừng vuốt tắt hẳn TorBox STRM.'
                      : 'Bấm ← để thoát: TV vẫn phát, điện thoại tự do (tắt app cũng được; khi đó không lưu được tiến độ Xem tiếp).',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
            ],
          );
        },
      ),
    );
  }
}

/// Thanh thời gian của remote: kéo thì chỉ phần này dựng lại, không phải cả màn.
class _TimeBar extends StatefulWidget {
  const _TimeBar({super.key, required this.position, required this.duration, required this.onSeek});
  final Duration position, duration;
  final ValueChanged<Duration>? onSeek;

  @override
  State<_TimeBar> createState() => _TimeBarState();
}

class _TimeBarState extends State<_TimeBar> {
  double? _drag;

  @override
  Widget build(BuildContext context) {
    final dur = widget.duration.inMilliseconds.toDouble();
    final pos = _drag ?? widget.position.inMilliseconds.toDouble().clamp(0, dur <= 0 ? 0 : dur).toDouble();
    return Column(
      children: [
        Slider(
          value: dur <= 0 ? 0 : pos,
          max: dur <= 0 ? 1 : dur,
          onChanged: dur <= 0 || widget.onSeek == null ? null : (v) => setState(() => _drag = v),
          onChangeEnd: (v) {
            setState(() => _drag = null);
            widget.onSeek?.call(Duration(milliseconds: v.round()));
          },
        ),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [Text(formatDuration(Duration(milliseconds: pos.round()))), Text(formatDuration(widget.duration))],
        ),
      ],
    );
  }
}
