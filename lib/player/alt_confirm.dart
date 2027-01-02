import 'package:material_ui/material_ui.dart';

import '../bridge.dart';

/// How long a player waits for the link of a picked source. The server answers within 50 seconds (a JAV version may have
/// to be copied into the store first); the rest is for a slow network.
const altLinkTimeout = Duration(seconds: 90);

/// A picked source the server opens only after the viewer agreed.
class AltConfirm {
  const AltConfirm({required this.key, required this.option, required this.reason});

  /// File the source was picked for.
  final String key;
  final AltOption option;
  final String reason;
}

/// Asks before opening a source that is not cached. False when the dialog is dismissed.
Future<bool> confirmUncached(BuildContext context, String reason) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Bản này chưa có sẵn'),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460),
        child: Text(reason.isEmpty ? 'Mở bản này có thể phải tải về trước, tốn thời gian và tính vào hạn mức.' : reason),
      ),
      actions: [
        TextButton(autofocus: true, onPressed: () => Navigator.pop(context, false), child: const Text('Chọn bản khác')),
        FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Vẫn mở')),
      ],
    ),
  );
  return ok ?? false;
}
