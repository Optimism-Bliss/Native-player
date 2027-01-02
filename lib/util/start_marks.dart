import 'dart:io';

import 'package:flutter/services.dart';

import 'log.dart';

/// How long the app took to get where it is, as one line in the log for each start (milliseconds since the system made
/// the process; on iOS since main).
class StartMarks {
  StartMarks._();

  static final Stopwatch _clock = Stopwatch();
  static final Map<String, int> _marks = {};
  static bool _logged = false;

  /// The first time something happens counts.
  static void add(String name) {
    if (_logged) return;
    _clock.start();
    _marks.putIfAbsent(name, () => _clock.elapsedMilliseconds);
  }

  static Future<void> log() async {
    if (_logged || _marks.isEmpty) return;
    _logged = true;
    var before = 0;
    if (Platform.isAndroid) {
      try {
        final age = await const MethodChannel('torboxstrm/page').invokeMethod<int>('age') ?? 0;
        if (age > 0) before = age - _clock.elapsedMilliseconds;
      } catch (_) {}
    }
    appLog('mở app (ms): ${[for (final m in _marks.entries) '${m.key} ${before + m.value}'].join(', ')}');
  }
}
