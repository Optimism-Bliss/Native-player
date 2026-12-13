import 'dart:async';

import 'package:iconsax_plus/iconsax_plus.dart';
import 'package:material_ui/material_ui.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../api/torbox_api.dart';
import '../auth/auth_store.dart';
import '../settings.dart';
import '../tv/tv_input.dart';
import '../util/tv_mode.dart';
import 'connect_screen.dart';
import 'native_shell_screen.dart';
import 'widgets/log_dialog.dart';

/// Kiểm tra phiên thiết bị đã lưu cho [server]: có token hợp lệ -> vào [NativeShellScreen],
/// chưa có -> mở [LoginScreen] native.
class AppEntryScreen extends StatefulWidget {
  const AppEntryScreen({super.key, required this.server, this.appOnlyHint = false});
  final Uri server;
  final bool appOnlyHint;

  @override
  State<AppEntryScreen> createState() => _AppEntryScreenState();
}

class _AppEntryScreenState extends State<AppEntryScreen> {
  AuthSession? _session;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final s = await AuthStore.loadFor(widget.server);
    if (!mounted) return;
    setState(() {
      _session = s;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    final s = _session;
    if (s != null) {
      return NativeShellScreen(server: widget.server, initialSession: s);
    }
    return LoginScreen(server: widget.server, appOnlyHint: widget.appOnlyHint);
  }
}

/// Màn hình đăng nhập native (Pha 1): nhận Bearer token thiết bị qua `/api/app/enroll`
/// hoặc quét QR / mã 8 ký tự qua `/api/app/device/*`.
class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key, required this.server, this.appOnlyHint = false});
  final Uri server;
  final bool appOnlyHint;

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  late final TorboxApiClient _api = TorboxApiClient(widget.server);
  final _user = TextEditingController();
  final _pass = TextEditingController();
  final _userFocus = FocusNode();
  final _passFocus = FocusNode();

  bool _checkingApi = true;
  String? _apiProblem;
  bool _hidePass = true;
  bool _busy = false;
  String? _error;

  DeviceLoginChallenge? _challenge;
  Timer? _pollTimer;

  @override
  void initState() {
    super.initState();
    _checkApi();
    _userFocus.addListener(() => _syncTvInput(_userFocus, 'Tài khoản', 'text', _user));
    _passFocus.addListener(() => _syncTvInput(_passFocus, 'Mật khẩu', 'password', _pass));
  }

  Future<void> _checkApi() async {
    if (!_checkingApi) {
      setState(() {
        _checkingApi = true;
        _apiProblem = null;
      });
    }
    String? problem;
    try {
      await _api.checkLoginApi();
    } on TorboxApiException catch (e) {
      problem = e.message;
    } catch (_) {
      problem = 'Không kiểm tra được API đăng nhập. Kiểm tra kết nối và thử lại.';
    }
    if (!mounted) return;
    setState(() {
      _apiProblem = problem;
      _checkingApi = false;
    });
  }

  void _syncTvInput(FocusNode node, String label, String kind, TextEditingController ctl) {
    if (!isTvDevice) return;
    if (node.hasFocus) {
      TvInput.focus(TvField(label: label, kind: kind, value: ctl.text), (action, text) async {
        if (!mounted) return false;
        if (action == 'enter') {
          if (ctl == _user) {
            _passFocus.requestFocus();
          } else {
            await _submit();
          }
        } else {
          setState(() => ctl.text = text);
        }
        return true;
      });
    } else {
      TvInput.blur();
    }
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    if (_userFocus.hasFocus || _passFocus.hasFocus) TvInput.blur();
    _userFocus.dispose();
    _passFocus.dispose();
    _user.dispose();
    _pass.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_checkingApi || _apiProblem != null || _busy) return;
    final user = _user.text.trim();
    final pass = _pass.text;
    if (user.isEmpty || pass.isEmpty) {
      setState(() => _error = 'Nhập đầy đủ tài khoản và mật khẩu.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final session = await _api.enroll(user: user, password: pass);
      if (!mounted) return;
      _goHome(session);
    } on TorboxApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = e.statusCode == 404 || (e.statusCode == 401 && e.message.trim().toLowerCase() == 'unauthorized')
            ? 'Máy chủ từ chối đăng nhập. Kiểm tra tài khoản, mật khẩu và quyền truy cập.'
            : e.message;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = 'Đăng nhập thất bại. Vui lòng thử lại.';
      });
    }
  }

  Future<void> _startQrLogin() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final challenge = await _api.startDeviceLogin();
      if (!mounted) return;
      setState(() {
        _busy = false;
        _challenge = challenge;
      });
      _pollTimer?.cancel();
      _pollTimer = Timer.periodic(const Duration(seconds: 2), (_) => _pollQr());
    } on TorboxApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = e.message;
      });
    }
  }

  Future<void> _pollQr() async {
    final ch = _challenge;
    if (ch == null || !mounted) return;
    try {
      final session = await _api.pollDeviceLogin(ch.deviceCode);
      if (!mounted || session == null) return;
      _pollTimer?.cancel();
      _goHome(session);
    } on TorboxApiException catch (e) {
      if (!mounted) return;
      _pollTimer?.cancel();
      setState(() {
        _challenge = null;
        _error = e.message;
      });
    } catch (_) {}
  }

  void _cancelQr() {
    _pollTimer?.cancel();
    setState(() => _challenge = null);
  }

  void _goHome(AuthSession session) {
    Navigator.of(context).pushAndRemoveUntil(
      MaterialPageRoute<void>(builder: (_) => NativeShellScreen(server: widget.server, initialSession: session)),
      (_) => false,
    );
  }

  void _changeServer() {
    Navigator.of(context).pushAndRemoveUntil(
      MaterialPageRoute<void>(
        builder: (_) => ConnectScreen(
          initialCode: ServerStore.code,
          initialIdentity: ServerStore.identity,
        ),
      ),
      (_) => false,
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final ch = _challenge;
    final problem = _apiProblem;

    return Scaffold(
      appBar: AppBar(
        title: Text(ServerStore.label(widget.server)),
        actions: [
          IconButton(
            tooltip: 'Nhật ký ứng dụng',
            onPressed: () => showAppLogDialog(context),
            icon: const Icon(IconsaxPlusLinear.document_text),
          ),
          TextButton.icon(
            onPressed: _changeServer,
            icon: const Icon(IconsaxPlusLinear.global_edit, size: 18),
            label: const Text('Đổi máy chủ'),
          ),
        ],
      ),
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 440),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Icon(IconsaxPlusBold.video_play, size: 52, color: scheme.primary),
                const SizedBox(height: 12),
                Text(
                  'Đăng nhập thiết bị',
                  textAlign: TextAlign.center,
                  style: theme.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 6),
                if (_checkingApi) ...[
                  const Text('Đang kiểm tra API đăng nhập…', textAlign: TextAlign.center),
                  const SizedBox(height: 16),
                  const LinearProgressIndicator(),
                ] else if (problem != null) ...[
                  Text(problem, textAlign: TextAlign.center, style: TextStyle(color: scheme.error)),
                  const SizedBox(height: 12),
                  const Text('Chưa gửi tài khoản hoặc mật khẩu.', textAlign: TextAlign.center),
                  const SizedBox(height: 20),
                  FilledButton(onPressed: _checkApi, child: const Text('Kiểm tra lại')),
                ] else ...[
                  Text(
                    widget.appOnlyHint
                        ? 'Đăng nhập để cấp quyền cho thiết bị này.'
                        : 'Dùng tài khoản trên máy chủ hoặc quét mã QR để đăng nhập.',
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
                  ),
                  const SizedBox(height: 24),
                ],
                if (_error != null) ...[
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: scheme.errorContainer.withValues(alpha: 0.45),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: scheme.error.withValues(alpha: 0.5)),
                    ),
                    child: Text(_error!, style: TextStyle(color: scheme.onErrorContainer)),
                  ),
                  const SizedBox(height: 16),
                ],
                if (!_checkingApi && problem == null && ch != null) ...[
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(20),
                      child: Column(
                        children: [
                          Container(
                            padding: const EdgeInsets.all(10),
                            decoration: BoxDecoration(
                              color: Colors.white,
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: QrImageView(
                              data: 'torboxstrm://device?c=${ch.userCode}',
                              size: 200,
                              backgroundColor: Colors.white,
                            ),
                          ),
                          const SizedBox(height: 14),
                          SelectableText(
                            ch.userCode,
                            style: theme.textTheme.headlineMedium?.copyWith(
                              fontWeight: FontWeight.bold,
                              letterSpacing: 3,
                            ),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            'Mở app TorBox STRM trên điện thoại đã đăng nhập, vào mục Duyệt thiết bị và nhập mã hoặc quét QR.',
                            textAlign: TextAlign.center,
                            style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                          ),
                          const SizedBox(height: 14),
                          OutlinedButton(onPressed: _cancelQr, child: const Text('Quay lại nhập mật khẩu')),
                        ],
                      ),
                    ),
                  ),
                ] else if (!_checkingApi && problem == null) ...[
                  TextField(
                    controller: _user,
                    focusNode: _userFocus,
                    autofocus: !isTvDevice,
                    enabled: !_busy,
                    textInputAction: TextInputAction.next,
                    autocorrect: false,
                    decoration: const InputDecoration(
                      labelText: 'Tài khoản',
                      prefixIcon: Icon(IconsaxPlusLinear.key),
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 14),
                  TextField(
                    controller: _pass,
                    focusNode: _passFocus,
                    enabled: !_busy,
                    obscureText: _hidePass,
                    textInputAction: TextInputAction.go,
                    onSubmitted: (_) => _submit(),
                    decoration: InputDecoration(
                      labelText: 'Mật khẩu',
                      prefixIcon: const Icon(IconsaxPlusLinear.lock_1),
                      border: const OutlineInputBorder(),
                      suffixIcon: TextButton(
                        onPressed: () => setState(() => _hidePass = !_hidePass),
                        child: Text(_hidePass ? 'Hiện' : 'Ẩn'),
                      ),
                    ),
                  ),
                  const SizedBox(height: 18),
                  FilledButton.icon(
                    onPressed: _busy ? null : _submit,
                    icon: _busy
                        ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                        : const Icon(IconsaxPlusLinear.login),
                    label: const Text('Đăng nhập'),
                  ),
                  const SizedBox(height: 10),
                  OutlinedButton.icon(
                    onPressed: _busy ? null : _startQrLogin,
                    icon: const Icon(IconsaxPlusLinear.scan_barcode),
                    label: const Text('Đăng nhập bằng QR / Mã (thiết bị khác duyệt)'),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
