import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';

import '../player/mpv_library.dart';
import 'log.dart';

/// Windows: what the runner does before Dart is there (windows/runner/start_up.cpp). It shows the window, opens the page
/// of last time in it ([rememberPage]), and notes how long each step takes. Elsewhere nothing happens.
class StartUp {
  static final DynamicLibrary? _exe = Platform.isWindows ? DynamicLibrary.executable() : null;

  static void Function(Pointer<Utf8>)? _find(String name) {
    try {
      return _exe?.lookupFunction<Void Function(Pointer<Utf8>), void Function(Pointer<Utf8>)>(name);
    } on ArgumentError {
      return null;
    }
  }

  static final _mark = _find('tbs_mark'), _warmUp = _find('tbs_warm_up');

  /// A step of opening the app is done; only the first time counts.
  static void mark(String step) {
    final f = _mark;
    if (f == null) return;
    using((a) => f(step.toNativeUtf8(allocator: a)));
  }

  /// "main=12 window=31 …", in milliseconds since the process was made.
  static String get marks {
    final f = _exe?.lookupFunction<Int32 Function(Pointer<Utf8>, Int32), int Function(Pointer<Utf8>, int)>('tbs_marks');
    if (f == null) return '';
    return using((a) {
      final size = f(nullptr, 0) + 64;
      final text = a<Uint8>(size).cast<Utf8>();
      f(text, size);
      return text.toDartString();
    });
  }

  static bool _told = false;

  /// One line in the log per start, soon after the page is there (the last steps of either side come then). It holds no
  /// address.
  static void report() {
    if (_told || _exe == null) return;
    _told = true;
    Timer(const Duration(seconds: 2), () => appLog('start-up (ms): $marks'));
  }

  /// The next start of the app opens this page at once, in [profile] and with [bridge] and [script] in it. Should the
  /// server not know [url], it opens [fallback].
  static void rememberPage({
    required String profile,
    required String url,
    required String fallback,
    required String bridge,
    required String script,
  }) => _note([profile, url, fallback, bridge, script]);

  /// The next start opens nothing by itself.
  static void forgetPage() => _note(null);

  static void _note(List<String>? fields) {
    if (_exe == null) return;
    final f = _exe!
        .lookupFunction<
          Void Function(Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>),
          void Function(Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>)
        >('tbs_remember_page');
    if (fields == null) return f(nullptr, nullptr, nullptr, nullptr, nullptr);
    using((a) {
      final [profile, url, fallback, bridge, script] = [for (final s in fields) s.toNativeUtf8(allocator: a)];
      f(profile, url, fallback, bridge, script);
    });
  }

  /// No page to open yet: the browser starts already, with [profile].
  static void warmUp(String profile) {
    final f = _warmUp;
    if (f == null) return;
    using((a) => f(profile.toNativeUtf8(allocator: a)));
  }

  static bool _player = false;

  /// The player's libraries, 130 MB, are left out of opening the app (windows/CMakeLists.txt). Once the page is there they
  /// are loaded beside everything else, so that the first film does not wait for them.
  static Future<void> loadPlayer() async {
    if (_exe == null || _player) return;
    _player = true;
    try {
      await Isolate.run(() {
        for (final name in const ['libmpv-2.dll', 'libEGL.dll', 'libGLESv2.dll']) {
          DynamicLibrary.open(name);
        }
      });
      MpvLibrary.ensureInitialized();
    } catch (e) {
      appLog('player libraries: $e');
    }
  }

  /// This start shows no page after all: the one the runner opened goes away.
  static void dropPage() => _exe?.lookupFunction<Void Function(), void Function()>('tbs_drop_page')();
}
