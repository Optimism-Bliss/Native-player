import 'dart:async';
import 'dart:io';

import 'package:iconsax_plus/iconsax_plus.dart';
import 'package:material_ui/material_ui.dart';

import '../api/torbox_api.dart';
import '../auth/auth_store.dart';
import '../player/direct_api_page_link.dart';
import '../player/tv_playback_prefs.dart';
import '../player/version_scorer.dart';
import '../settings.dart';
import '../tv/protocol.dart';
import '../tv/remote_screen.dart';
import '../tv/sender.dart';
import '../tv/tv_home.dart';
import '../update/update_ui.dart';
import '../update/updater.dart';
import '../util/tv_mode.dart';
import 'connect_screen.dart';
import 'history_screen.dart';
import 'login_screen.dart';
import 'qr_scan_screen.dart';
import 'role_screen.dart';
import 'tabs/discover_tab.dart';
import 'tabs/home_tab.dart';
import 'tabs/library_tab.dart';
import 'widgets/log_dialog.dart';

/// Màn hình chính Native App (Pha 3):
/// 4 tab: Trang chủ, Thư viện, Khám phá, Tài khoản (hồ sơ, lịch sử, TV LAN, thiết bị).
class NativeShellScreen extends StatefulWidget {
  const NativeShellScreen({super.key, required this.server, required this.initialSession});
  final Uri server;
  final AuthSession initialSession;

  @override
  State<NativeShellScreen> createState() => _NativeShellScreenState();
}

class _NativeShellScreenState extends State<NativeShellScreen> {
  late final TorboxApiClient _api = TorboxApiClient(widget.server, session: widget.initialSession);
  int _tab = 0;
  BootstrapData? _data;
  PairedTv? _tv;
  QualityProfile _qprof = QualityProfile.auto;
  String _appVersion = '';
  String? _error;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    Updater.currentVersion().then((v) {
      if (mounted) setState(() => _appVersion = v);
    });
    _refresh();
  }

  Future<void> _onUnauthorized() async {
    await AuthStore.clear();
    if (!mounted) return;
    Navigator.of(context).pushAndRemoveUntil(
      MaterialPageRoute<void>(builder: (_) => LoginScreen(server: widget.server)),
      (_) => false,
    );
  }

  Future<void> _refresh() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final results = await Future.wait([_api.bootstrap(), PairedTv.load(), QualityProfileStore.load()]);
      if (!mounted) return;
      setState(() {
        _data = results[0] as BootstrapData;
        _tv = results[1] as PairedTv?;
        _qprof = results[2] as QualityProfile;
        _loading = false;
      });
    } on TorboxApiException catch (e) {
      if (!mounted) return;
      if (e.isUnauthorized) {
        await _onUnauthorized();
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
      if (mounted) _snack(e.message);
    }
  }

  Future<void> _createProfileDialog() async {
    final nameCtl = TextEditingController();
    final pinCtl = TextEditingController();
    var hideJav = false;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: const Text('Tạo hồ sơ mới'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: nameCtl,
                autofocus: true,
                decoration: const InputDecoration(labelText: 'Tên hồ sơ', border: OutlineInputBorder()),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: pinCtl,
                obscureText: true,
                keyboardType: TextInputType.number,
                maxLength: 6,
                decoration: const InputDecoration(labelText: 'Mã PIN 6 số (tuỳ chọn)', border: OutlineInputBorder()),
              ),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Ẩn nội dung người lớn / JAV'),
                value: hideJav,
                onChanged: (v) => setS(() => hideJav = v ?? false),
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Huỷ')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Lưu')),
          ],
        ),
      ),
    );
    if (ok != true || !mounted) return;
    try {
      await _api.saveProfile(
        name: nameCtl.text,
        pin: pinCtl.text.trim().isEmpty ? null : pinCtl.text.trim(),
        hideJav: hideJav,
      );
      if (mounted) await _refresh();
    } catch (e) {
      if (mounted) _snack('$e');
    }
  }

  Future<void> _deleteProfile(ProfileInfo p) async {
    try {
      await _api.deleteProfile(p.pid);
      if (mounted) await _refresh();
    } catch (e) {
      if (mounted) _snack('$e');
    }
  }

  Future<void> _changePasswordDialog() async {
    final oldCtl = TextEditingController();
    final newCtl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Đổi mật khẩu'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: oldCtl,
              obscureText: true,
              decoration: const InputDecoration(labelText: 'Mật khẩu hiện tại', border: OutlineInputBorder()),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: newCtl,
              obscureText: true,
              decoration: const InputDecoration(labelText: 'Mật khẩu mới', border: OutlineInputBorder()),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Huỷ')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Đổi')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    try {
      await _api.changePassword(oldPassword: oldCtl.text, newPassword: newCtl.text);
      if (mounted) _snack('Đã cập nhật mật khẩu.');
    } catch (e) {
      if (mounted) _snack('$e');
    }
  }

  Future<void> _pairTv() async {
    final raw = await QrScanScreen.scan(context, title: 'Quét QR trên TV');
    if (raw == null || !mounted) return;
    final link = PairLink.parse(raw);
    if (link == null) {
      _snack('Mã QR không phải mã ghép đôi TV.');
      return;
    }
    try {
      final tv = await TvClient.pair(link);
      await PairedTv.save(tv);
      if (!mounted) return;
      setState(() => _tv = tv);
      _snack('Đã ghép với ${tv.name}.');
    } on TvError catch (e) {
      if (mounted) _snack(e.message);
    }
  }

  Future<void> _openTvRemote(PairedTv tv) async {
    final tvClient = TvClient(tv);
    final bridge = DirectApiPageLink(_api);
    final session = TvSession(
      client: tvClient,
      toPage: (event) async {
        final res = await bridge.resolveRawEvent(event);
        if (res != null) await tvClient.page(res);
      },
    );
    unawaited(session.start());
    await Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => TvRemoteScreen(session: session, tvName: tv.name)),
    );
    session.stop();
    await bridge.dispose();
    tvClient.close();
  }

  Future<void> _unpairTv() async {
    await PairedTv.save(null);
    if (mounted) setState(() => _tv = null);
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
        builder: (_) => ConnectScreen(
          initial: ServerStore.hidden ? null : widget.server,
          initialCode: ServerStore.code,
          initialIdentity: ServerStore.identity,
        ),
      ),
      (_) => false,
    );
  }

  void _snack(String msg) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= 720;
    final titles = ['Trang chủ', 'Thư viện', 'Khám phá', 'Tài khoản'];
    final body = switch (_tab) {
      0 => HomeTab(api: _api, onUnauthorized: _onUnauthorized),
      1 => LibraryTab(api: _api, onUnauthorized: _onUnauthorized),
      2 => DiscoverTab(api: _api, onUnauthorized: _onUnauthorized),
      _ => _buildAccountTab(context),
    };

    const destinations = [
      NavigationDestination(icon: Icon(IconsaxPlusLinear.home_2), label: 'Trang chủ'),
      NavigationDestination(icon: Icon(IconsaxPlusLinear.video_play), label: 'Thư viện'),
      NavigationDestination(icon: Icon(IconsaxPlusLinear.search_normal_1), label: 'Khám phá'),
      NavigationDestination(icon: Icon(IconsaxPlusLinear.monitor_mobbile), label: 'Tài khoản'),
    ];

    return Scaffold(
      appBar: AppBar(
        title: Text('${titles[_tab]} · ${ServerStore.label(widget.server)}'),
        actions: [
          if (_tab == 3)
            IconButton(
              tooltip: 'Làm mới',
              onPressed: _loading ? null : _refresh,
              icon: const Icon(IconsaxPlusLinear.refresh),
            ),
          IconButton(tooltip: 'Đổi máy chủ', onPressed: _changeServer, icon: const Icon(IconsaxPlusLinear.global_edit)),
          IconButton(tooltip: 'Đăng xuất', onPressed: _logout, icon: const Icon(IconsaxPlusLinear.logout)),
        ],
      ),
      body: wide
          ? Row(
              children: [
                NavigationRail(
                  selectedIndex: _tab,
                  onDestinationSelected: (i) => setState(() => _tab = i),
                  labelType: NavigationRailLabelType.all,
                  destinations: const [
                    NavigationRailDestination(icon: Icon(IconsaxPlusLinear.home_2), label: Text('Trang chủ')),
                    NavigationRailDestination(icon: Icon(IconsaxPlusLinear.video_play), label: Text('Thư viện')),
                    NavigationRailDestination(icon: Icon(IconsaxPlusLinear.search_normal_1), label: Text('Khám phá')),
                    NavigationRailDestination(icon: Icon(IconsaxPlusLinear.monitor_mobbile), label: Text('Tài khoản')),
                  ],
                ),
                const VerticalDivider(width: 1),
                Expanded(child: body),
              ],
            )
          : body,
      bottomNavigationBar: wide
          ? null
          : NavigationBar(
              selectedIndex: _tab,
              onDestinationSelected: (i) => setState(() => _tab = i),
              destinations: destinations,
            ),
    );
  }

  Widget _buildAccountTab(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final data = _data;
    final tv = _tv;

    if (_loading && data == null) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null && data == null) {
      return Center(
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
      );
    }
    if (data == null) return const SizedBox.shrink();

    return RefreshIndicator(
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
                          '${data.username}${data.admin ? ' · Admin' : ''}',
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
                      if (data.serverIdentity != null && data.serverIdentity!.isNotEmpty)
                        Chip(label: Text('Identity: ${data.serverIdentity}')),
                      Chip(label: Text('ACCESS_MODE: ${data.accessMode}')),
                      if (data.disableWebUi) const Chip(label: Text('Browserless')),
                      Chip(label: Text(data.playLinkAuth ? 'Link phát có chữ ký' : 'Link phát tự do')),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 10,
                    runSpacing: 8,
                    children: [
                      FilledButton.tonalIcon(
                        onPressed: () => Navigator.of(context).push(
                          MaterialPageRoute<void>(builder: (_) => WatchHistoryScreen(api: _api)),
                        ),
                        icon: const Icon(IconsaxPlusLinear.document_text),
                        label: const Text('Lịch sử xem'),
                      ),
                      OutlinedButton.icon(
                        onPressed: _approveDeviceDialog,
                        icon: const Icon(IconsaxPlusLinear.monitor),
                        label: const Text('Duyệt mã TV'),
                      ),
                      OutlinedButton.icon(
                        onPressed: _changePasswordDialog,
                        icon: const Icon(IconsaxPlusLinear.lock_1),
                        label: const Text('Đổi mật khẩu'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(child: Text('Hồ sơ', style: theme.textTheme.titleSmall)),
              if (data.profiles.length < 4)
                TextButton.icon(
                  onPressed: _createProfileDialog,
                  icon: const Icon(IconsaxPlusLinear.add, size: 16),
                  label: const Text('Tạo hồ sơ'),
                ),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final p in data.profiles)
                InputChip(
                  label: Text('${p.name}${p.hasPin ? ' · PIN' : ''}'),
                  selected: p.current,
                  onSelected: (_) => _selectProfile(p),
                  onDeleted: p.pid > 0 ? () => _deleteProfile(p) : null,
                ),
            ],
          ),
          const SizedBox(height: 20),
          Text('TV trong mạng LAN', style: theme.textTheme.titleSmall),
          const SizedBox(height: 8),
          Card(
            child: ListTile(
              leading: const Icon(IconsaxPlusLinear.monitor),
              title: Text(tv != null ? tv.name : 'Chưa ghép đôi TV'),
              subtitle: Text(tv != null ? '${tv.host}:${tv.port}' : 'Quét QR trên TV để phát và điều khiển trực tiếp'),
              trailing: Wrap(
                spacing: 4,
                children: [
                  if (tv != null) ...[
                    TextButton(onPressed: () => _openTvRemote(tv), child: const Text('Điều khiển')),
                    IconButton(
                      tooltip: 'Bỏ ghép',
                      icon: const Icon(IconsaxPlusLinear.close_circle),
                      onPressed: _unpairTv,
                    ),
                  ] else if (QrScanScreen.available)
                    TextButton.icon(
                      onPressed: _pairTv,
                      icon: const Icon(IconsaxPlusLinear.scan_barcode, size: 16),
                      label: const Text('Quét QR TV'),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 20),
          Text('Cài đặt ứng dụng & Phát', style: theme.textTheme.titleSmall),
          const SizedBox(height: 8),
          Card(
            child: Column(
              children: [
                ListTile(
                  leading: const Icon(IconsaxPlusLinear.video_play),
                  title: const Text('Chất lượng nguồn ưu tiên'),
                  subtitle: Text(_qprof.label),
                  trailing: DropdownButton<QualityProfile>(
                    value: _qprof,
                    underline: const SizedBox.shrink(),
                    onChanged: (v) async {
                      if (v == null) return;
                      await QualityProfileStore.save(v);
                      if (mounted) setState(() => _qprof = v);
                    },
                    items: [
                      for (final p in QualityProfile.values) DropdownMenuItem(value: p, child: Text(p.label)),
                    ],
                  ),
                ),
                if (TvPlaybackPrefs.available) ...[
                  const Divider(height: 1),
                  SwitchListTile(
                    secondary: const Icon(IconsaxPlusLinear.monitor),
                    title: const Text('Khớp tần số màn hình (TV)'),
                    subtitle: const Text('Chuyển 24/25/30 Hz theo phim khi phát'),
                    value: TvPlaybackPrefs.matchFrameRate,
                    onChanged: (v) async {
                      await TvPlaybackPrefs.setMatchFrameRate(v);
                      if (mounted) setState(() {});
                    },
                  ),
                  const Divider(height: 1),
                  SwitchListTile(
                    secondary: const Icon(IconsaxPlusLinear.cpu),
                    title: const Text('Giải mã tương thích (TV)'),
                    subtitle: const Text('Bật nếu phát không lên hình (mở lại app để áp dụng)'),
                    value: TvPlaybackPrefs.compat,
                    onChanged: (v) async {
                      await TvPlaybackPrefs.setCompat(v);
                      if (mounted) setState(() {});
                    },
                  ),
                  const Divider(height: 1),
                  ListTile(
                    leading: const Icon(IconsaxPlusLinear.monitor_mobbile),
                    title: const Text('Về màn hình chờ TV (QR)'),
                    subtitle: const Text('Nhận phát từ điện thoại qua mạng LAN'),
                    onTap: () => Navigator.of(context).pushAndRemoveUntil(
                      MaterialPageRoute<void>(builder: (_) => TvHome(server: widget.server)),
                      (_) => false,
                    ),
                  ),
                ],
                if (Platform.isAndroid || Platform.environment['TORBOXSTRM_ASK_ROLE'] == '1') ...[
                  const Divider(height: 1),
                  ListTile(
                    leading: const Icon(IconsaxPlusLinear.mobile),
                    title: const Text('Đổi vai trò thiết bị'),
                    subtitle: Text(isTvDevice ? 'Đang dùng chế độ TV' : 'Đang dùng chế độ Điện thoại / Máy tính'),
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(builder: (_) => RoleScreen(server: widget.server)),
                    ),
                  ),
                ],
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(IconsaxPlusLinear.global_edit),
                  title: const Text('Máy chủ & Identity'),
                  subtitle: Text(ServerStore.label(widget.server)),
                  onTap: _changeServer,
                ),
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(IconsaxPlusLinear.refresh_circle),
                  title: const Text('Kiểm tra cập nhật'),
                  subtitle: Text(_appVersion.isEmpty ? 'Kiểm tra bản phát hành mới' : 'Đang dùng: $_appVersion'),
                  onTap: () => checkForUpdate(context),
                ),
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(IconsaxPlusLinear.document_text),
                  title: const Text('Nhật ký ứng dụng'),
                  subtitle: const Text('Xem hoặc sao chép log chẩn đoán'),
                  onTap: () => showAppLogDialog(context),
                ),
              ],
            ),
          ),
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
    );
  }
}
