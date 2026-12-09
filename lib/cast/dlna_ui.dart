/// "Phát lên TV (DLNA)": pick a TV on the home network, then a remote for it.
library;

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:iconsax_plus/iconsax_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../util/format.dart';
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
  @override
  State<DlnaRemoteScreen> createState() => _DlnaRemoteScreenState();
}

class _DlnaRemoteScreenState extends State<DlnaRemoteScreen> {
  double? _drag;

  @override
  void dispose() {
    unawaited(widget.session.close());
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
          final dur = st.duration.inMilliseconds.toDouble();
          final pos = _drag ?? st.position.inMilliseconds.toDouble().clamp(0, dur <= 0 ? 0 : dur);
          return ListView(
            padding: const EdgeInsets.all(20),
            children: [
              Text(s.media.title, style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(height: 8),
              Text(switch (st.state) {
                'PLAYING' => 'Đang phát trên TV',
                'PAUSED_PLAYBACK' => 'Tạm dừng',
                'TRANSITIONING' || '' => 'Đang mở trên TV…',
                'STOPPED' || 'NO_MEDIA_PRESENT' => 'Đã dừng',
                _ => st.state,
              }),
              if (st.path == DlnaPath.relay)
                const Padding(
                  padding: EdgeInsets.only(top: 8),
                  child: Text(
                    'TV đang nhận phim qua máy này: giữ app mở và máy ở cùng Wi-Fi tới khi xem xong.',
                    style: TextStyle(color: Colors.orange),
                  ),
                ),
              if (st.error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(st.error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
                ),
              const SizedBox(height: 24),
              Slider(
                value: dur <= 0 ? 0 : pos.toDouble(),
                max: dur <= 0 ? 1 : dur,
                onChanged: dur <= 0 ? null : (v) => setState(() => _drag = v),
                onChangeEnd: (v) async {
                  setState(() => _drag = null);
                  await s.seekTo(Duration(milliseconds: v.round()));
                },
              ),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [Text(formatDuration(Duration(milliseconds: pos.round()))), Text(formatDuration(st.duration))],
              ),
              const SizedBox(height: 16),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  IconButton.filledTonal(
                    iconSize: 32,
                    onPressed: () => s.seekTo(st.position - const Duration(seconds: 10)),
                    icon: const Icon(IconsaxPlusLinear.backward_10_seconds),
                  ),
                  const SizedBox(width: 16),
                  IconButton.filled(
                    iconSize: 48,
                    onPressed: s.togglePause,
                    icon: Icon(st.playing ? IconsaxPlusBold.pause : IconsaxPlusBold.play),
                  ),
                  const SizedBox(width: 16),
                  IconButton.filledTonal(
                    iconSize: 32,
                    onPressed: () => s.seekTo(st.position + const Duration(seconds: 10)),
                    icon: const Icon(IconsaxPlusLinear.forward_10_seconds),
                  ),
                ],
              ),
              const SizedBox(height: 24),
              OutlinedButton.icon(
                onPressed: () => Navigator.pop(context),
                icon: const Icon(IconsaxPlusLinear.stop),
                label: const Text('Dừng phát trên TV'),
              ),
            ],
          );
        },
      ),
    );
  }
}
