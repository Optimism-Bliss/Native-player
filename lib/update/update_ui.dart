import 'dart:async';
import 'dart:io';

import 'package:iconsax_plus/iconsax_plus.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../util/log.dart';
import '../util/snack.dart';
import 'updater.dart';

bool _checking = false;

/// Checks GitHub Releases and offers the update. [automatic] runs quietly at
/// startup (at most every 30 minutes, honours "skip this version"); a manual
/// check also says when the app is already up to date.
///
/// [over] runs what is shown on screen (the browser screen moves its web page out of the way for it, or shows nothing
/// at a bad moment); [say] shows a short message.
Future<void> checkForUpdate(
  BuildContext context, {
  bool automatic = false,
  Future<void> Function(Future<void> Function() show)? over,
  void Function(String text)? say,
}) async {
  final tell = say ?? (text) => showSnack(context, text);
  if (_checking) return automatic ? null : tell('Đang kiểm tra bản mới…');
  _checking = true;
  try {
    final AppRelease? release;
    try {
      release = await Updater.available(automatic: automatic);
    } catch (e) {
      appLog('update check failed: $e');
      if (!automatic && context.mounted) tell('Không kiểm tra được bản mới. Thử lại sau, hoặc kiểm tra mạng.');
      return;
    }
    final current = await Updater.currentVersion();
    if (!context.mounted) return;
    if (release == null) {
      if (!automatic) tell('Đang dùng bản mới nhất ($current)');
      return;
    }
    final found = release;
    Future<void> offer() => _offer(context, found, current: current, automatic: automatic, say: tell);
    await (over == null ? offer() : over(offer));
  } finally {
    _checking = false;
  }
}

Future<void> _offer(
  BuildContext context,
  AppRelease release, {
  required String current,
  required bool automatic,
  required void Function(String text) say,
}) async {
  if (!context.mounted) return;
  final choice = await showDialog<String>(
    context: context,
    builder: (context) => AlertDialog(
      icon: const Icon(IconsaxPlusLinear.refresh_circle),
      title: Text('Có bản mới ${release.name}'),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('Bạn đang dùng $current.', style: Theme.of(context).textTheme.bodyMedium),
              if (release.notes.isNotEmpty) ...[
                const SizedBox(height: 12),
                Text(release.notes, style: Theme.of(context).textTheme.bodySmall),
              ],
              if (release.asset == null) ...[
                const SizedBox(height: 12),
                Text(
                  Platform.isIOS
                      ? 'Trên iPhone / iPad: tải file TorBox-STRM-ios.ipa ở trang tải rồi cài đè bằng công cụ bạn đã dùng '
                            '(TrollStore, AltStore, SideStore…). Dữ liệu và đăng nhập được giữ nguyên.'
                      : Updater.portable
                      ? 'Bản portable không tự cập nhật: tải file TorBox-STRM-windows-x64-portable.zip ở trang tải, '
                            'thoát app rồi giải nén đè lên thư mục đang dùng.'
                      : 'Bản này chưa có file cho thiết bị của bạn; mở trang tải để xem.',
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        if (automatic) TextButton(onPressed: () => Navigator.pop(context, 'skip'), child: const Text('Bỏ qua bản này')),
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Để sau')),
        FilledButton(
          // focused at once: on a TV the remote's OK updates, arrows reach the other buttons
          autofocus: true,
          onPressed: () => Navigator.pop(context, release.asset == null ? 'page' : 'update'),
          child: Text(release.asset == null ? 'Mở trang tải' : 'Cập nhật'),
        ),
      ],
    ),
  );
  if (!context.mounted) return;
  switch (choice) {
    case 'skip':
      await Updater.skip(release);
    case 'page':
      await launchUrl(release.page, mode: LaunchMode.externalApplication);
    case 'update':
      await _downloadAndInstall(context, release, say);
  }
}

Future<void> _downloadAndInstall(BuildContext context, AppRelease release, void Function(String text) say) async {
  final progress = ValueNotifier<double?>(null);
  final cancel = Completer<void>();
  final navigator = Navigator.of(context);
  // "Huỷ", or Back: the download stops
  final dialog = DialogRoute<void>(
    context: context,
    barrierDismissible: false,
    builder: (context) => AlertDialog(
      title: Text('Đang tải ${release.name}'),
      content: ValueListenableBuilder<double?>(
        valueListenable: progress,
        builder: (context, p, _) => Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            LinearProgressIndicator(value: p),
            const SizedBox(height: 8),
            Text(p == null ? 'Đang kết nối…' : '${(p * 100).toStringAsFixed(0)}%'),
          ],
        ),
      ),
      actions: [TextButton(autofocus: true, onPressed: () => Navigator.pop(context), child: const Text('Huỷ'))],
    ),
  );
  unawaited(navigator.push(dialog).whenComplete(() => cancel.isCompleted ? null : cancel.complete()));
  final File file;
  try {
    file = await Updater.download(release.asset!, (p) => progress.value = p, cancel: cancel.future);
  } catch (e) {
    appLog('update download failed: $e');
    if (!dialog.isActive) return; // stopped by the user
    navigator.removeRoute(dialog);
    return say('Không tải được bản mới: ${_reason(e)}');
  }
  if (!dialog.isActive) return;
  navigator.removeRoute(dialog);
  try {
    final done = await Updater.install(release, file);
    if (Platform.isLinux && done) {
      say('Đã cập nhật. Mở lại app để dùng bản mới.');
    } else if (Platform.isAndroid && !done) {
      say('Hãy cho phép TorBox STRM cài ứng dụng, rồi bấm Cập nhật lần nữa.');
    }
  } catch (e) {
    appLog('update install failed: $e');
    say('Không cập nhật được: ${_reason(e)}');
  }
}

String _reason(Object e) => switch (e) {
  TimeoutException() => 'mạng đứng quá lâu, thử lại sau.',
  SocketException() => 'mất kết nối mạng.',
  HttpException(:final message) => message,
  FileSystemException(:final message) => message,
  _ => '$e',
};
