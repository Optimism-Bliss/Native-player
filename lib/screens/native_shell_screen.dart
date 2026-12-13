import 'package:iconsax_plus/iconsax_plus.dart';
import 'package:material_ui/material_ui.dart';

import '../api/torbox_api.dart';
import '../auth/auth_store.dart';
import '../settings.dart';
import 'browser_screen.dart';
import 'connect_screen.dart';
import 'login_screen.dart';

/// Màn hình trung tâm Pha 1 (sau khi đã đăng nhập bằng Bearer token thiết bị):
/// - Nạp `/api/app/bootstrap` (tài khoản, hồ sơ, danh sách thiết bị, trạng thái `ACCESS_MODE`).
/// - Quản lý hồ sơ (gồm PIN), duyệt mã QR cho thiết bị TV, thu hồi thiết bị.
/// - Giữ lối vào WebView tạm thời (khi `ACCESS_MODE=open`) trong lúc chờ Pha 2 xây Home/Library native.
class NativeShellScreen extends StatefulWidget {
  const NativeShellScreen({super.key, required this.server, required this.initialSession});
  final Uri server;
  final AuthSession initialSession;

  @override
  State<NativeShellScreen> createState() => _NativeShellScreenState();
}

class _NativeShellScreenState extends State<NativeShellScreen> {
  late final TorboxApiClient _api = TorboxApiClient(widget.server, session: widget.initialSession);
  BootstrapData? _data;
  String? _error;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final data = await _api.bootstrap();
      if (!mounted) return;
      setState(() {
        _data = data;
        _loading = false;
      });
    } on TorboxApiException catch (e) {
      if (!mounted) return;
      if (e.isUnauthorized) {
        await AuthStore.clear();
        if (!mounted) return;
        Navigator.of(context).pushAndRemoveUntil(
          MaterialPageRoute<void>(builder: (_) => LoginScreen(server: widget.server)),
          (_) => false,
        );
        return;
      }
      setState(() {
        _loading = false;
        _error = e.message;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '$e';
      });
    }
  }

  Future<void> _selectProfile(ProfileInfo p) async {
    var pin = '';
    if (p.hasPin) {
      final entered = await _askPin(p.name);
      if (entered == null) return;
      pin = entered;
    }
    try {
      await _api.selectProfile(p.pid, pin: pin);
      if (!mounted) return;
      await _refresh();
    } on TorboxApiException catch (e) {
      if (!mounted) return;
      _snack(e.message);
    }
  }

  Future<String?> _askPin(String name) {
    final ctl = TextEditingController();
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Nhập PIN · $name'),
        content: TextField(
          controller: ctl,
          autofocus: true,
          obscureText: true,
          keyboardType: TextInputType.number,
          maxLength: 6,
          decoration: const InputDecoration(labelText: 'Mã PIN 6 số', border: OutlineInputBorder()),
          onSubmitted: (v) => Navigator.pop(ctx, v.trim()),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Huỷ')),
          FilledButton(onPressed: () => Navigator.pop(ctx, ctl.text.trim()), child: const Text('Mở')),
        ],
      ),
    );
  }

  Future<void> _approveDeviceDialog() async {
    final ctl = TextEditingController();
    final code = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Duyệt thiết bị khác'),
        content: TextField(
          controller: ctl,
          autofocus: true,
          textCapitalization: TextCapitalization.characters,
          decoration: const InputDecoration(
            labelText: 'Mã 8 ký tự trên TV (vd ABCD-EFGH)',
            border: OutlineInputBorder(),
          ),
          onSubmitted: (v) => Navigator.pop(ctx, v.trim()),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Huỷ')),
          FilledButton(onPressed: () => Navigator.pop(ctx, ctl.text.trim()), child: const Text('Cho phép')),
        ],
      ),
    );
    if (code == null || code.isEmpty || !mounted) return;
    try {
      await _api.approveDeviceCode(code);
      if (!mounted) return;
      _snack('Đã cho phép thiết bị có mã $code.');
      await _refresh();
    } on TorboxApiException catch (e) {
      if (mounted) _snack(e.message);
    }
  }

  Future<void> _revokeDevice(AppDeviceInfo dev) async {
    try {
      await _api.revokeDevice(deviceId: dev.deviceId);
      if (!mounted) return;
      _snack('Đã thu hồi "${dev.deviceName}".');
      await _refresh();
    } on TorboxApiException catch (e) {
      if (mounted) _snack(e.message);
    }
  }

  Future<void> _revokeOthers() async {
    try {
      final n = await _api.revokeDevice(others: true);
      if (!mounted) return;
      _snack('Đã đăng xuất $n thiết bị khác.');
      await _refresh();
    } on TorboxApiException catch (e) {
      if (mounted) _snack(e.message);
    }
  }

  Future<void> _logout() async {
    await _api.logout();
    if (!mounted) return;
    Navigator.of(context).pushAndRemoveUntil(
      MaterialPageRoute<void>(builder: (_) => LoginScreen(server: widget.server)),
      (_) => false,
    );
  }

  void _changeServer() {
    Navigator.of(context).pushAndRemoveUntil(
      MaterialPageRoute<void>(
        builder: (_) => ConnectScreen(initial: ServerStore.hidden ? null : widget.server, initialCode: ServerStore.code),
      ),
      (_) => false,
    );
  }

  void _openTempWeb() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => BrowserScreen(server: widget.server)),
    );
  }

  void _snack(String msg) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final data = _data;

    return Scaffold(
      appBar: AppBar(
        title: Text('TorBox STRM · ${ServerStore.label(widget.server)}'),
        actions: [
          IconButton(tooltip: 'Làm mới', onPressed: _loading ? null : _refresh, icon: const Icon(IconsaxPlusLinear.refresh)),
          IconButton(tooltip: 'Đổi máy chủ', onPressed: _changeServer, icon: const Icon(IconsaxPlusLinear.global_edit)),
          IconButton(tooltip: 'Đăng xuất', onPressed: _logout, icon: const Icon(IconsaxPlusLinear.logout)),
        ],
      ),
      body: _loading && data == null
          ? const Center(child: CircularProgressIndicator())
          : _error != null && data == null
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(_error!, textAlign: TextAlign.center),
                    const SizedBox(height: 12),
                    FilledButton(onPressed: _refresh, child: const Text('Thử lại')),
                  ],
                ),
              ),
            )
          : data == null
          ? const SizedBox.shrink()
          : RefreshIndicator(
              onRefresh: _refresh,
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Icon(IconsaxPlusBold.tick_circle, color: scheme.primary),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Text(
                                  'Đã xác thực thiết bị (${data.username}${data.admin ? ' · Admin' : ''})',
                                  style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              Chip(label: Text('Server ${data.serverVersion}')),
                              Chip(label: Text('ACCESS_MODE: ${data.accessMode}')),
                              Chip(label: Text(data.playLinkAuth ? 'Link phát có chữ ký' : 'Link phát tự do')),
                            ],
                          ),
                          const SizedBox(height: 12),
                          Text(
                            'Pha 1 hoàn tất: app đang giữ Bearer token thiết bị & gọi API trực tiếp. Giao diện duyệt phim/Home/Library native sẽ thay thế hoàn toàn WebView ở Pha 2.',
                            style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                          ),
                          const SizedBox(height: 12),
                          Wrap(
                            spacing: 10,
                            runSpacing: 8,
                            children: [
                              FilledButton.icon(
                                onPressed: _openTempWeb,
                                icon: const Icon(IconsaxPlusLinear.play_circle),
                                label: Text(data.appOnly ? 'Thử mở WebView (LAN)' : 'Mở kho phim (Web tạm thời)'),
                              ),
                              OutlinedButton.icon(
                                onPressed: _approveDeviceDialog,
                                icon: const Icon(IconsaxPlusLinear.monitor),
                                label: const Text('Duyệt mã TV'),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                  if (data.profiles.isNotEmpty) ...[
                    const SizedBox(height: 16),
                    Text('Hồ sơ', style: theme.textTheme.titleSmall),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final p in data.profiles)
                          ChoiceChip(
                            label: Text('${p.name}${p.hasPin ? ' 🔒' : ''}'),
                            selected: p.current,
                            onSelected: (_) => _selectProfile(p),
                          ),
                      ],
                    ),
                  ],
                  const SizedBox(height: 20),
                  Row(
                    children: [
                      Expanded(child: Text('Thiết bị đã đăng ký (${data.devices.length})', style: theme.textTheme.titleSmall)),
                      if (data.devices.where((d) => d.active && !d.current).isNotEmpty)
                        TextButton(onPressed: _revokeOthers, child: const Text('Đăng xuất thiết bị khác')),
                    ],
                  ),
                  const SizedBox(height: 8),
                  for (final dev in data.devices)
                    Card(
                      child: ListTile(
                        leading: Icon(
                          dev.platform == 'ios'
                              ? IconsaxPlusLinear.mobile
                              : dev.platform == 'androidtv'
                              ? IconsaxPlusLinear.monitor
                              : IconsaxPlusLinear.monitor_mobbile,
                        ),
                        title: Text('${dev.deviceName}${dev.current ? ' (máy này)' : ''}'),
                        subtitle: Text(
                          '${dev.platform}${dev.appVersion != null ? ' · v${dev.appVersion}' : ''}'
                          '${dev.ip != null ? ' · ${dev.ip}' : ''}'
                          '${dev.active ? '' : ' · Đã thu hồi'}',
                        ),
                        trailing: dev.active && !dev.current
                            ? IconButton(
                                tooltip: 'Thu hồi',
                                icon: const Icon(IconsaxPlusLinear.close_circle),
                                onPressed: () => _revokeDevice(dev),
                              )
                            : null,
                      ),
                    ),
                ],
              ),
            ),
    );
  }
}
