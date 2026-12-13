import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../util/log.dart';

/// Hiển thị các dòng nhật ký gần nhất (đã che host nếu dùng Identity / mã máy chủ).
Future<void> showAppLogDialog(BuildContext context) async {
  final text = readLogTail();
  await showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Nhật ký ứng dụng'),
      content: SizedBox(
        width: 560,
        height: 360,
        child: SingleChildScrollView(
          child: SelectableText(
            text.isEmpty ? 'Chưa có nhật ký.' : text,
            style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () async {
            await Clipboard.setData(ClipboardData(text: text));
            if (ctx.mounted) {
              ScaffoldMessenger.of(ctx).showSnackBar(const SnackBar(content: Text('Đã sao chép nhật ký.')));
            }
          },
          child: const Text('Sao chép'),
        ),
        FilledButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('Đóng')),
      ],
    ),
  );
}
