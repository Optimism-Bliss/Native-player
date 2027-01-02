import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';

import '../settings.dart';

/// The app's own connection to the user's server, kept between questions. A new one costs three round trips before the
/// first answer, to a server that may be an ocean away. Everything asked while a film is opened or plays goes over it:
/// the reports every 20 seconds keep it open for the next question about a film.
class ServerLine {
  static HttpClient get client => _client ??= make();
  static HttpClient? _client;

  static HttpClient make() => HttpClient()
    ..connectionTimeout = const Duration(seconds: 15)
    // closed on this side first: the server does it after 75 seconds without use
    ..idleTimeout = const Duration(seconds: 55);

  /// No answer over [used]: it may be dead without anybody having said so (another network, a nap of the device). What
  /// is still under way over it goes on.
  static void drop(HttpClient used) {
    if (identical(_client, used)) _client = null;
    used.close();
  }

  static Timer? _greeting;

  /// Opens it before the first question, and keeps it open for the first minutes: that is when a film is looked for.
  static void greet({int times = 6}) {
    _greeting?.cancel();
    Future<void> hello() async {
      try {
        final app = WidgetsBinding.instance.lifecycleState;
        if (app == AppLifecycleState.paused || app == AppLifecycleState.detached) return;
        final server = await ServerStore.load();
        if (server == null) return;
        final req = await client.getUrl(server.resolve('/health')).timeout(const Duration(seconds: 8));
        await (await req.close().timeout(const Duration(seconds: 8))).drain<void>();
      } catch (_) {
        // whoever needs the server finds out, and says so
      }
    }

    var left = times;
    void next() {
      unawaited(hello());
      if (--left > 0) _greeting = Timer(const Duration(seconds: 50), next);
    }

    next();
  }

  @visibleForTesting
  static void reset() {
    _greeting?.cancel();
    _client?.close(force: true);
    _client = null;
  }
}
