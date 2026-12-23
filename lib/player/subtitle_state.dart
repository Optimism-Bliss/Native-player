import 'dart:convert';

import '../bridge.dart';

class SubtitleSearchState {
  const SubtitleSearchState({
    this.key,
    this.loading = false,
    this.results = const [],
    this.note = '',
    this.languages = '',
  });
  final String? key;
  final bool loading;
  final List<ServerSubtitle> results;
  final String note;
  final String languages;

  bool get done => key != null && !loading;
}

/// Subtitle files come in UTF-8 (with or without BOM), UTF-16 or older
/// single-byte encodings; mpv needs UTF-8 text.
String decodeSubtitle(List<int> bytes) {
  if (bytes.length >= 2) {
    final le = bytes[0] == 0xFF && bytes[1] == 0xFE;
    final be = bytes[0] == 0xFE && bytes[1] == 0xFF;
    if (le || be) {
      final units = <int>[];
      for (var i = 2; i + 1 < bytes.length; i += 2) {
        units.add(le ? bytes[i] | (bytes[i + 1] << 8) : (bytes[i] << 8) | bytes[i + 1]);
      }
      return String.fromCharCodes(units);
    }
  }
  var start = 0;
  if (bytes.length >= 3 && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF) start = 3;
  try {
    return utf8.decode(bytes.sublist(start));
  } on FormatException {
    // Not UTF-8: Latin-1 keeps the bytes; old Vietnamese code pages (VNI,
    // TCVN3) need converting to Unicode before use.
    return latin1.decode(bytes.sublist(start));
  }
}

/// What the subtitle sheet shows about a live translation.
class SubtitleTranslationState {
  const SubtitleTranslationState({
    required this.source,
    this.done = 0,
    this.total = 0,
    this.running = false,
    this.error = '',
    this.provider = '',
    this.saved = false,
  });
  final ServerSubtitle source;

  /// The finished translation was saved on the server (in the subtitle list for next time).
  final bool saved;
  final int done;
  final int total;
  final bool running;
  final String error;
  final String provider;
}

/// What the subtitle sheet shows about "Tự khớp thời gian".
class SubtitleSyncState {
  const SubtitleSyncState({
    required this.source,
    required this.state,
    this.step = '',
    this.error = '',
    this.scale = 1,
    this.offset = Duration.zero,
    this.method = '',
    this.note = '',
    this.confident = false,
  });
  final ServerSubtitle source;

  /// running | done | error
  final String state;
  final String step;
  final String error;
  final double scale;
  final Duration offset;
  final String method;
  final String note;
  final bool confident;
}
