import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../settings.dart';
import 'fullscreen.dart';

/// Android: set at start-up (app files folder) so the log can be read in the app.
/// Log folder on phones (Android: app support dir; iOS: Documents, shown in the Files app).
String? androidLogDir;

/// Desktop builds have no console, so problems are also written to
/// %LOCALAPPDATA%\TorBoxSTRM\torbox-strm.log (Windows) or
/// ~/.local/state/torbox-strm.log (Linux). Android uses logcat.
String get logFilePath {
  if (androidLogDir != null) return '$androidLogDir/torbox-strm.log';
  final dir = Platform.isWindows
      ? '${Platform.environment['LOCALAPPDATA']}\\TorBoxSTRM'
      : '${Platform.environment['HOME']}/.local/state';
  return '$dir${Platform.pathSeparator}torbox-strm.log';
}

/// Last [lines] lines of the log file (desktop), for the in-app log viewer.
String readLogTail([int lines = 200]) {
  try {
    final all = File(logFilePath).readAsLinesSync();
    // lines written before the address was kept out of the log
    return ServerStore.redact(all.skip(all.length > lines ? all.length - lines : 0).join('\n'));
  } catch (e) {
    return 'Chưa có nhật ký ($e)';
  }
}

const _logLimit = 512 * 1024;
RandomAccessFile? _log;
String _logPath = '';
final Stopwatch _sinceLine = Stopwatch();

/// The line is with the system when this returns, so it is there however the app ends. It is not forced onto the disk:
/// only a power cut could lose it, and the screen stood still meanwhile (milliseconds a line, a dozen lines per start).
void appLog(String message) {
  message = ServerStore.redact(message);
  debugPrint(message);
  if (!isDesktop && androidLogDir == null) return;
  try {
    final log = _openLog();
    final end = log.lengthSync(); // another copy of the app may have written too (Linux)
    if (end > _logLimit) log.truncateSync(0);
    log.setPositionSync(end > _logLimit ? 0 : end);
    log.writeFromSync(utf8.encode('${DateTime.now().toIso8601String()} $message\n'));
  } catch (_) {
    _log = null;
  }
}

/// Kept open between lines. Opened again when it has to be elsewhere, or has been deleted (iOS shows it in Files).
RandomAccessFile _openLog() {
  final path = logFilePath, open = _log;
  final checked = _sinceLine.isRunning && _sinceLine.elapsed < const Duration(seconds: 2);
  _sinceLine
    ..reset()
    ..start();
  if (open != null && path == _logPath && (checked || File(path).existsSync())) return open;
  try {
    open?.closeSync();
  } catch (_) {}
  final file = File(path);
  file.parent.createSync(recursive: true);
  _logPath = path;
  return _log = file.openSync(mode: FileMode.writeOnlyAppend);
}

/// Set at startup when the platform WebView cannot work (e.g. no WebView2
/// runtime on Windows); the browser screen shows it instead of a blank page.
String? webViewProblem;
