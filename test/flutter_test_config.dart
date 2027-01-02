import 'dart:async';

import 'package:torbox_strm_player/player/film_links.dart';

/// Tests give the player the links they wrote, without asking a server that does not exist.
class _AsWritten extends FilmLinks {
  @override
  void look(Uri url, {bool guess = false}) {}
  @override
  Future<String> forPlayer(Uri url, {bool ahead = false}) async => url.toString();
}

Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  FilmLinks.instance = _AsWritten();
  await testMain();
}
