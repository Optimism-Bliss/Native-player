import 'package:material_ui/material_ui.dart';

/// Short message at the bottom of the screen; nothing when the screen is already gone.
void showSnack(BuildContext context, String text) {
  if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
}
