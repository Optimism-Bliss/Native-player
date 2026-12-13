import 'dart:async';

import 'package:iconsax_plus/iconsax_plus.dart';
import 'package:material_ui/material_ui.dart';

import '../connect_code.dart';
import '../identity.dart';
import '../settings.dart';
import '../tv/tv_input.dart';
import '../update/update_ui.dart';
import '../util/links.dart';
import '../util/tv_mode.dart';
import 'login_screen.dart';
import 'qr_scan_screen.dart';
import 'widgets/log_dialog.dart';

/// Màn hình kết nối máy chủ: nhập URL trực tiếp, mã `TBS1-...`,
/// định danh ngắn gọn `TBS01` / `TBS01#PIN`, hoặc token offline `TBID1-...`.
class ConnectScreen extends StatefulWidget {
  const ConnectScreen({super.key, this.initial, this.initialCode, this.initialIdentity});
  final Uri? initial;

  /// Mã máy chủ cũ nếu đã kết nối bằng `TBS1-...`.
  final String? initialCode;

  /// Định danh ngắn gọn nếu đã kết nối bằng `TBS01` / `TBID1-...`.
  final String? initialIdentity;

  @override
  State<ConnectScreen> createState() => _ConnectScreenState();
}

class _ConnectScreenState extends State<ConnectScreen> {
  late final TextEditingController _url = TextEditingController(
    text: widget.initialIdentity ?? widget.initialCode ?? widget.initial?.toString() ?? '',
  );
  StreamSubscription<String>? _links;

  final FocusNode _field = FocusNode();

  /// TV: điện thoại đã ghép có thể nhập tên định danh, mã hoặc URL.
  void _onFieldFocus() {
    if (!isTvDevice) return;
    if (_field.hasFocus) {
      TvInput.focus(TvField(label: 'Identity (TBS01), mã hoặc URL', kind: 'url', value: _url.text), (action, text) async {
        if (!mounted) return false;
        if (action == 'enter') {
          await _connect();
        } else {
          setState(() => _url.text = text);
        }
        return true;
      });
    } else {
      TvInput.blur();
    }
  }

  @override
  void initState() {
    super.initState();
    _field.addListener(_onFieldFocus);
    // Mở từ QR/deep link: torboxstrm://connect?c=... hoặc ?id=TBS01
    _links = AppLinks.stream.listen(_fromLink);
    for (final l in AppLinks.take((l) => codeFromLink(l) != null)) {
      _fromLink(l);
    }
  }

  void _fromLink(String raw) {
    final code = codeFromLink(raw);
    if (code == null || !mounted) return;
    _url.text = code;
    _connect();
  }

  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _field.removeListener(_onFieldFocus);
    if (_field.hasFocus) TvInput.blur();
    _field.dispose();
    _links?.cancel();
    _url.dispose();
    super.dispose();
  }

  /// Quét QR chứa deep link `torboxstrm://connect?...`, `TBS01`, `TBID1-...`, `TBS1-...`, hoặc URL.
  Future<void> _scan() async {
    final raw = await QrScanScreen.scan(context, title: 'Quét mã / Identity máy chủ');
    if (raw == null || !mounted) return;
    final trimmed = raw.trim();
    final link = appLinkFromScan(trimmed);
    final code = link == null ? null : codeFromLink(link);
    final value = code ??
        ((IdentitySpec.parse(trimmed) != null ||
                looksLikeServerCode(trimmed) ||
                (Uri.tryParse(trimmed)?.hasScheme == true && trimmed.startsWith('http')))
            ? trimmed
            : null);
    if (value == null) {
      setState(() => _error = 'Mã QR này không phải Identity hoặc máy chủ TorBox STRM.');
      return;
    }
    _url.text = value;
    setState(() => _error = null);
    await _connect();
  }

  Future<void> _connect() async {
    final input = _url.text.trim();
    if (input.isEmpty) {
      setState(() => _error = 'Nhập Identity (VD: TBS01), token TBID1- hoặc URL máy chủ.');
      return;
    }

    final viaCode = looksLikeServerCode(input);
    final identitySpec = viaCode ? null : IdentitySpec.parse(input);

    final Uri server;
    String? viaIdentity;
    String? code;

    if (viaCode) {
      final decoded = decodeServerCode(input);
      if (decoded == null) {
        setState(() => _error = 'Mã máy chủ không đúng — kiểm tra lại từng ký tự (hoặc quét QR).');
        return;
      }
      server = decoded;
      code = encodeServerCode(server);
    } else if (identitySpec != null) {
      setState(() {
        _busy = true;
        _error = null;
      });
      final resolved = await IdentityRegistryStore.resolve(identitySpec);
      if (!mounted) return;
      final uri = resolved.uri;
      if (uri == null) {
        setState(() {
          _busy = false;
          _error = resolved.error ?? 'Không tra cứu được Identity.';
        });
        return;
      }
      server = uri;
      viaIdentity = resolved.identity;
    } else {
      final normalized = ServerStore.normalize(input);
      if (normalized == null) {
        setState(
          () => _error = 'Địa chỉ hoặc Identity không hợp lệ. Ví dụ: TBS01, TBS01#1234 hoặc https://media.example.com',
        );
        return;
      }
      server = normalized;
    }

    setState(() {
      _busy = true;
      _error = null;
    });
    final result = await probeServer(server);
    if (!mounted) return;
    setState(() => _busy = false);
    final hiddenHost = viaCode || viaIdentity != null;
    switch (result) {
      case ProbeResult.ok:
      case ProbeResult.appOnly:
        await ServerStore.save(server, viaCode: code, viaIdentity: viaIdentity);
        if (!mounted) return;
        Navigator.of(context).pushReplacement(
          MaterialPageRoute(
            builder: (_) => AppEntryScreen(server: server, appOnlyHint: result == ProbeResult.appOnly),
          ),
        );
      case ProbeResult.notTorboxStrm:
        setState(() => _error = 'Máy chủ có phản hồi nhưng không phải TorBox STRM.');
      case ProbeResult.certificate:
        setState(() => _error = 'Chứng chỉ HTTPS của máy chủ không hợp lệ.');
      case ProbeResult.unreachable:
        setState(
          () => _error =
              'Không kết nối được tới ${viaIdentity ?? (hiddenHost ? 'máy chủ' : server.host)}. Kiểm tra ${hiddenHost ? 'mạng / cấu hình Identity' : 'địa chỉ và mạng'}.',
        );
    }
  }

  Future<void> _openIdentitySettings() async {
    var reg = await IdentityRegistryStore.loadRegistryUrl() ?? '';
    var aliases = await IdentityRegistryStore.loadAliases();
    if (!mounted) return;

    final regCtrl = TextEditingController(text: reg);
    final aliasNameCtrl = TextEditingController();
    final aliasUrlCtrl = TextEditingController();
    String? dialogErr;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: const Text('Registry & Identity máy chủ'),
          content: SizedBox(
            width: 440,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    'Đặt Registry URL để tự giải mã TBS01 / TBS01#PIN từ file <id>.json, hoặc gán alias cục bộ để thử nghiệm trực tiếp trên server khác.',
                    style: Theme.of(ctx).textTheme.bodySmall,
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: regCtrl,
                    autocorrect: false,
                    decoration: const InputDecoration(
                      labelText: 'Registry URL (tuỳ chọn)',
                      hintText: 'https://raw.githubusercontent.com/.../ids',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Text('Alias cục bộ (thử nghiệm nhanh)', style: Theme.of(ctx).textTheme.titleSmall),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      SizedBox(
                        width: 110,
                        child: TextField(
                          controller: aliasNameCtrl,
                          autocorrect: false,
                          textCapitalization: TextCapitalization.characters,
                          decoration: const InputDecoration(
                            labelText: 'Identity',
                            hintText: 'TBS01',
                            border: OutlineInputBorder(),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: aliasUrlCtrl,
                          autocorrect: false,
                          keyboardType: TextInputType.url,
                          decoration: const InputDecoration(
                            labelText: 'URL server đích',
                            hintText: 'https://srv-test.example.com',
                            border: OutlineInputBorder(),
                          ),
                        ),
                      ),
                      const SizedBox(width: 4),
                      IconButton(
                        tooltip: 'Thêm alias',
                        icon: const Icon(IconsaxPlusLinear.add),
                        onPressed: () async {
                          final norm = IdentityCrypto.normalizeName(aliasNameCtrl.text);
                          final uri = ServerStore.normalize(aliasUrlCtrl.text);
                          if (norm == null || uri == null) {
                            setLocal(() => dialogErr = 'Nhập Identity (3-24 ký tự, VD TBS01) và URL hợp lệ.');
                            return;
                          }
                          await IdentityRegistryStore.saveAlias(norm, uri.toString());
                          aliases = await IdentityRegistryStore.loadAliases();
                          aliasNameCtrl.clear();
                          aliasUrlCtrl.clear();
                          setLocal(() => dialogErr = null);
                        },
                      ),
                    ],
                  ),
                  if (dialogErr != null) ...[
                    const SizedBox(height: 8),
                    Text(dialogErr!, style: TextStyle(color: Theme.of(ctx).colorScheme.error, fontSize: 12)),
                  ],
                  if (aliases.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    for (final e in aliases.entries)
                      ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: Text(e.key, style: const TextStyle(fontWeight: FontWeight.w600)),
                        subtitle: Text(e.value, maxLines: 1, overflow: TextOverflow.ellipsis),
                        trailing: IconButton(
                          tooltip: 'Xoá alias',
                          icon: const Icon(IconsaxPlusLinear.close_circle, size: 18),
                          onPressed: () async {
                            await IdentityRegistryStore.removeAlias(e.key);
                            aliases = await IdentityRegistryStore.loadAliases();
                            setLocal(() {});
                          },
                        ),
                        onTap: () {
                          _url.text = e.key;
                          Navigator.of(ctx).pop();
                        },
                      ),
                  ],
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('Đóng')),
            FilledButton(
              onPressed: () async {
                final pendingName = aliasNameCtrl.text.trim();
                final pendingUrl = aliasUrlCtrl.text.trim();
                if (pendingName.isNotEmpty || pendingUrl.isNotEmpty) {
                  final norm = IdentityCrypto.normalizeName(pendingName);
                  final uri = ServerStore.normalize(pendingUrl);
                  if (norm == null || uri == null) {
                    setLocal(() => dialogErr = 'Alias đang nhập chưa hợp lệ (Identity VD: TBS01 + URL).');
                    return;
                  }
                  await IdentityRegistryStore.saveAlias(norm, uri.toString());
                }
                await IdentityRegistryStore.saveRegistryUrl(regCtrl.text);
                if (ctx.mounted) Navigator.of(ctx).pop();
              },
              child: const Text('Lưu'),
            ),
          ],
        ),
      ),
    );
    regCtrl.dispose();
    aliasNameCtrl.dispose();
    aliasUrlCtrl.dispose();
    if (mounted) setState(() => _error = null);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final trimmed = _url.text.trim();
    final insecure = trimmed.startsWith('http://');
    final isCodeOrId = looksLikeServerCode(trimmed) || IdentitySpec.parse(trimmed) != null;
    return Scaffold(
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 440),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Icon(IconsaxPlusBold.video_play, size: 64, color: theme.colorScheme.primary),
                const SizedBox(height: 16),
                Text(
                  'TorBox STRM',
                  textAlign: TextAlign.center,
                  style: theme.textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 8),
                Text(
                  'Nhập tên Identity ngắn gọn (TBS01), token TBID1-, mã TBS1- hoặc URL máy chủ (phiên bản browserless).',
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                ),
                const SizedBox(height: 24),
                TextField(
                  controller: _url,
                  focusNode: _field,
                  autofocus: true,
                  enabled: !_busy,
                  keyboardType: TextInputType.url,
                  autocorrect: false,
                  textInputAction: TextInputAction.go,
                  onChanged: (_) => setState(() {}),
                  onSubmitted: (_) => _connect(),
                  decoration: InputDecoration(
                    labelText: 'Identity (TBS01), token hoặc URL',
                    hintText: 'TBS01 hoặc TBS01#PIN hoặc https://...',
                    prefixIcon: Icon(isCodeOrId ? IconsaxPlusLinear.key : IconsaxPlusLinear.global),
                    border: const OutlineInputBorder(),
                    errorText: _error,
                    errorMaxLines: 3,
                    suffixIcon: QrScanScreen.available && !isTvDevice
                        ? IconButton(
                            tooltip: 'Quét QR Identity / mã máy chủ',
                            icon: const Icon(IconsaxPlusLinear.scan_barcode),
                            onPressed: _busy ? null : _scan,
                          )
                        : null,
                    helperText: insecure ? 'HTTP không mã hoá: chỉ dùng trong mạng nội bộ.' : null,
                  ),
                ),
                const SizedBox(height: 16),
                FilledButton.icon(
                  onPressed: _busy ? null : _connect,
                  icon: _busy
                      ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(IconsaxPlusLinear.login),
                  label: const Text('Kết nối'),
                ),
                const SizedBox(height: 8),
                TextButton.icon(
                  onPressed: _busy ? null : _openIdentitySettings,
                  icon: const Icon(IconsaxPlusLinear.global_edit, size: 18),
                  label: const Text('Cấu hình Registry / Alias Identity'),
                ),
                const SizedBox(height: 4),
                Wrap(
                  alignment: WrapAlignment.center,
                  spacing: 8,
                  children: [
                    TextButton.icon(
                      onPressed: _busy ? null : () => showAppLogDialog(context),
                      icon: const Icon(IconsaxPlusLinear.document_text, size: 16),
                      label: const Text('Nhật ký'),
                    ),
                    TextButton.icon(
                      onPressed: _busy ? null : () => checkForUpdate(context),
                      icon: const Icon(IconsaxPlusLinear.refresh_circle, size: 16),
                      label: const Text('Kiểm tra cập nhật'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
